import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common/shared_state.dart';
import 'package:flutter_hbb/common/session_hud/capability_store.dart';
import 'package:flutter_hbb/common/session_hud/command_registry.dart';
import 'package:flutter_hbb/common/session_hud/hud_tokens.dart';
import 'package:flutter_hbb/common/widgets/toolbar.dart';
import 'package:flutter_hbb/mobile/widgets/hud/mobile_hud_surface.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/mobile/widgets/floating_mouse.dart';
import 'package:flutter_hbb/mobile/widgets/floating_mouse_widgets.dart';
import 'package:flutter_hbb/mobile/widgets/gesture_help.dart';
import 'package:flutter_hbb/models/chat_model.dart';
import 'package:flutter_keyboard_visibility/flutter_keyboard_visibility.dart';
import 'package:flutter_svg/svg.dart';
import 'package:get/get.dart';
import 'package:provider/provider.dart';

import '../../common.dart';
import '../../common/widgets/overlay.dart';
import '../../common/widgets/dialog.dart';
import '../../common/widgets/remote_input.dart';
import '../../models/input_model.dart';
import '../../models/model.dart';
import '../../models/platform_model.dart';
import '../../utils/image.dart';
import '../screen_rotation.dart';
import '../session_keep_alive.dart';
import '../soft_keyboard/soft_keyboard.dart';
import '../widgets/dialog.dart';
import '../widgets/custom_scale_widget.dart';

final initText = kSoftKeyboardSentinelChar * 1024;

// Workaround for Android (default input method, Microsoft SwiftKey keyboard) when using physical keyboard.
// When connecting a physical keyboard, `KeyEvent.physicalKey.usbHidUsage` are wrong is using Microsoft SwiftKey keyboard.
// https://github.com/flutter/flutter/issues/159384
// https://github.com/flutter/flutter/issues/159383
void _disableAndroidSoftKeyboard({bool? isKeyboardVisible}) {
  if (isAndroid) {
    if (isKeyboardVisible != true) {
      // `enable_soft_keyboard` will be set to `true` when clicking the keyboard icon, in `openKeyboard()`.
      gFFI.invokeMethod("enable_soft_keyboard", false);
    }
  }
}

bool shouldMobileFocusHiddenSoftKeyboard({
  required bool showEdit,
  required bool hasActiveDialog,
  required bool hudAllowsSoftKeyboard,
}) =>
    showEdit && !hasActiveDialog && !hudAllowsSoftKeyboard;

bool shouldMobileDisableAndroidSoftKeyboardOnHide({
  required bool openingSoftKeyboard,
  required bool hasChatOverlay,
  required bool hasActiveDialog,
  required bool hudAllowsSoftKeyboard,
  required bool peerReady,
}) =>
    !openingSoftKeyboard &&
    !hasChatOverlay &&
    !hasActiveDialog &&
    !hudAllowsSoftKeyboard &&
    peerReady;

EdgeInsets computeKeyHelpBarPadding({
  required bool isLandscape,
  required EdgeInsets viewPadding,
  required EdgeInsets viewInsets,
  required EdgeInsets systemGestureInsets,
}) {
  final bottomSafe = viewInsets.bottom > 0
      ? 0.0
      : (isLandscape ? math.max(8.0, viewPadding.bottom) : viewPadding.bottom);
  if (!isLandscape) {
    return EdgeInsets.fromLTRB(6.0, 0.0, 8.0, bottomSafe);
  }
  final leftPad = math.max(14.0, systemGestureInsets.left - viewPadding.left);
  final rightPad =
      math.max(24.0, systemGestureInsets.right - viewPadding.right);
  return EdgeInsets.fromLTRB(leftPad, 0.0, rightPad, bottomSafe);
}

bool handleMobileLocalKeyEvent(KeyEvent event,
    {required bool remoteFocused, required InputModel inputModel}) {
  if (event is KeyUpEvent && inputModel.isViewOnly) {
    // View-only skips normal modifier cleanup; stale physical keys would
    // otherwise look like touch selections in the input helper.
    inputModel.handleKeyUpEventModifiers(event);
  }
  if (!remoteFocused &&
      event is KeyUpEvent &&
      const [
        PhysicalKeyboardKey.controlLeft,
        PhysicalKeyboardKey.controlRight,
        PhysicalKeyboardKey.altLeft,
        PhysicalKeyboardKey.altRight,
        PhysicalKeyboardKey.shiftLeft,
        PhysicalKeyboardKey.shiftRight,
        PhysicalKeyboardKey.metaLeft,
        PhysicalKeyboardKey.metaRight,
      ].contains(event.physicalKey)) {
    // Local UI may consume key-ups while the remote input path still owns
    // the modifiers pressed before focus moved.
    inputModel.handleKeyEvent(event);
  }
  return false;
}

class RemotePage extends StatefulWidget {
  RemotePage(
      {Key? key,
      required this.id,
      this.loginMethod = '',
      this.password,
      this.isSharedPassword,
      this.forceRelay})
      : super(key: key);

  final String id;
  final String loginMethod;
  final String? password;
  final bool? isSharedPassword;
  final bool? forceRelay;

  @override
  State<RemotePage> createState() => _RemotePageState(id);
}

class _RemotePageState extends State<RemotePage> with WidgetsBindingObserver {
  Timer? _timer;
  bool _showBar = !isWebDesktop;
  bool _showGestureHelp = false;
  Orientation? _currentOrientation;
  final _uniqueKey = UniqueKey();
  Timer? _iosKeyboardWorkaroundTimer;

  final _blockableOverlayState = BlockableOverlayState();
  final _keepAlive = SessionKeepAlive();
  final _screenRotation = MobileScreenRotationController();

  static const EventChannel _androidImeVisibilityChannel =
      EventChannel('org.rustdesk.rustdesk/ime_visibility');

  final keyboardVisibilityController = KeyboardVisibilityController();
  late final StreamSubscription<bool> keyboardSubscription;
  StreamSubscription<dynamic>? _androidImeSubscription;
  bool _useNativeAndroidImeVisibility = false;
  bool _nativeAndroidImeVisible = false;
  final FocusNode _mobileFocusNode = FocusNode();

  bool get _isSoftKeyboardVisible => _useNativeAndroidImeVisibility
      ? _nativeAndroidImeVisible
      : keyboardVisibilityController.isVisible;
  final FocusNode _physicalFocusNode = FocusNode();
  var _showEdit = false; // use soft keyboard
  bool _openingSoftKeyboard = false;
  bool _hudAllowsSoftKeyboard = false;
  double _lastBottomInset = 0.0;
  bool _metricsSyncScheduled = false;

  Worker? _waylandKeyboardGateWorker;
  Worker? _dialogWorker;
  bool _waylandKeyboardGateInitialized = false;

  InputModel get inputModel => gFFI.inputModel;
  SessionID get sessionId => gFFI.sessionId;

  final TextEditingController _textController =
      TextEditingController(text: initText);

  // Soft keyboard input: the hidden field's editing values go through an
  // interpreter, and what it derives from them is sent in order.
  late final _softKeyboardInput = SoftKeyboardInput(
    controller: _textController,
    focusNode: _mobileFocusNode,
    sentinel: initText,
    createInterpreter: (initial) => createSoftKeyboardInterpreter(
      isIOS: isIOS,
      useReducer: mainGetLocalBoolOptionSync(kOptionMobileImeInput),
      initial: initial,
    ),
    dispatcher: SoftKeyboardDispatcher(
      sendBackspace: () => inputModel.inputKey('VK_BACK'),
      sendText: _sendSoftKeyboardText,
    ),
    isAllowed: () => inputModel.keyboardInputAllowed,
    reopenKeyboard: _openKeyboardUnlocked,
    platform: isIOS ? 'ios' : (isAndroid ? 'android' : 'other'),
  );

  _RemotePageState(String id) {
    initSharedStates(id);
    gFFI.chatModel.voiceCallStatus.value = VoiceCallStatus.notStarted;
    gFFI.dialogManager.loadMobileActionsOverlayVisible();
  }

  @override
  void initState() {
    super.initState();
    gFFI.ffiModel.updateEventListener(sessionId, widget.id);
    gFFI.start(
      widget.id,
      loginMethod: widget.loginMethod,
      password: widget.password,
      isSharedPassword: widget.isSharedPassword,
      forceRelay: widget.forceRelay,
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual, overlays: []);
      gFFI.dialogManager
          .showLoading(translate('Connecting...'), onCancel: closeConnection);
    });
    WakelockManager.enable(_uniqueKey);
    _keepAlive.attach();
    _physicalFocusNode.requestFocus();
    HardwareKeyboard.instance.addHandler(_handleLocalKeyEvent);
    _softKeyboardInput.attach();
    gFFI.inputModel.listenToMouse(true);
    gFFI.qualityMonitorModel.checkShowQualityMonitor(sessionId);
    keyboardSubscription =
        keyboardVisibilityController.onChange.listen((visible) {
      if (!_useNativeAndroidImeVisibility) {
        onSoftKeyboardChanged(visible);
      }
    });
    if (isAndroid) {
      _androidImeSubscription = _androidImeVisibilityChannel
          .receiveBroadcastStream()
          .listen(
        (dynamic event) {
          if (event is! bool || !mounted) return;
          final wasNative = _useNativeAndroidImeVisibility;
          final prevVisible = _nativeAndroidImeVisible;
          _useNativeAndroidImeVisibility = true;
          _nativeAndroidImeVisible = event;
          if (wasNative ? prevVisible != event : event) {
            onSoftKeyboardChanged(event);
          }
        },
        onError: (_) {
          _useNativeAndroidImeVisibility = false;
        },
      );
    }
    gFFI.chatModel
        .changeCurrentKey(MessageKey(widget.id, ChatModel.clientModeID));
    _blockableOverlayState.applyFfi(gFFI);
    gFFI.imageModel.addCallbackOnFirstImage((String peerId) {
      gFFI.recordingModel
          .updateStatus(bind.sessionGetIsRecording(sessionId: gFFI.sessionId));
      if (gFFI.recordingModel.start) {
        showToast(translate('Automatically record outgoing sessions'));
      }
      _disableAndroidSoftKeyboard(isKeyboardVisible: _isSoftKeyboardVisible);
      // Bind all session shortcut actions directly from the Single-Source
      // Command Registry and pre-warm capability snapshot for zero-jitter HUD.
      if (mounted) {
        final hudStore = SessionCapabilityStore.obtain(widget.id);
        unawaited(hudStore.refreshAsync(gFFI));
        SessionCommandRegistry.bindToShortcutModel(
          context: context,
          id: widget.id,
          ffi: gFFI,
          onMobileTextChat: () =>
              onPressedTextChat(widget.id, requestSoftKeyboard: false),
        );
      }
    });
    WidgetsBinding.instance.addObserver(this);

    inputModel.keyboardInputAllowed = true;

    // Wayland sessions may use clipboard-based text input on the controlled side.
    // Require explicit user confirmation before allowing soft-keyboard and
    // clipboard-assisted text input. Physical keyboard events are not gated here.
    _waylandKeyboardGateWorker = ever(gFFI.ffiModel.pi.isSet, (bool isSet) {
      if (isSet) {
        _initWaylandKeyboardGateIfNeeded();
      }
    });
    _dialogWorker = ever(gFFI.dialogManager.activeDialogCount, (int count) {
      if (count > 0) {
        _dismissHiddenSoftKeyboardForDialog();
      } else if (mounted &&
          shouldMobileDisableAndroidSoftKeyboardOnHide(
            openingSoftKeyboard: _openingSoftKeyboard,
            hasChatOverlay: gFFI.chatModel.chatWindowOverlayEntry != null,
            hasActiveDialog: false,
            hudAllowsSoftKeyboard: _hudAllowsSoftKeyboard,
            peerReady: gFFI.ffiModel.pi.version.isNotEmpty,
          ) &&
          !_showEdit) {
        _disableAndroidSoftKeyboard(isKeyboardVisible: _isSoftKeyboardVisible);
      }
    });
    if (gFFI.ffiModel.pi.isSet.value) {
      _initWaylandKeyboardGateIfNeeded();
    }
  }

  @override
  Future<void> dispose() async {
    _keepAlive.detach();
    HardwareKeyboard.instance.removeHandler(_handleLocalKeyEvent);
    _softKeyboardInput.detach();
    WidgetsBinding.instance.removeObserver(this);
    // Close the session up-front. `gFFI.close()` below only calls `sessionClose`
    // after several awaits (canvas save, image update, the `enable_soft_keyboard`
    // platform call), so if the app is backgrounded while this page is disposing,
    // dispose can be suspended before reaching it and the connection is never torn
    // down. The reconnect then re-attaches to the leaked session and is stuck on
    // "Connecting...". Dispatching it here makes teardown happen synchronously on
    // pop; the `sessionClose` in `gFFI.close()` becomes a no-op once removed.
    inputModel.releaseAllKeys();
    unawaited(bind.sessionClose(sessionId: sessionId));
    unawaited(_screenRotation.restore());
    _screenRotation.dispose();
    // https://github.com/flutter/flutter/issues/64935
    super.dispose();
    gFFI.dialogManager.hideMobileActionsOverlay(store: false);
    gFFI.inputModel.listenToMouse(false);
    gFFI.imageModel.disposeImage();
    gFFI.cursorModel.disposeImages();
    await gFFI.invokeMethod("enable_soft_keyboard", true);
    _mobileFocusNode.dispose();
    _physicalFocusNode.dispose();
    clearWaylandKeyboardPromptSuppressedForConnection(sessionId.toString());
    _waylandKeyboardGateWorker?.dispose();
    _dialogWorker?.dispose();
    inputModel.keyboardInputAllowed = true;
    await gFFI.close();
    _timer?.cancel();
    _iosKeyboardWorkaroundTimer?.cancel();
    gFFI.dialogManager.dismissAll();
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual,
        overlays: SystemUiOverlay.values);
    WakelockManager.disable(_uniqueKey);
    await keyboardSubscription.cancel();
    await _androidImeSubscription?.cancel();
    SessionCapabilityStore.release(widget.id);
    removeSharedStates(widget.id);
    // `on_voice_call_closed` should be called when the connection is ended.
    // The inner logic of `on_voice_call_closed` will check if the voice call is active.
    // Only one client is considered here for now.
    gFFI.chatModel.onVoiceCallClosed("End connection");
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();
    if (!mounted || isWebDesktop || _metricsSyncScheduled) return;
    _metricsSyncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _metricsSyncScheduled = false;
      if (!mounted) return;
      final views = WidgetsBinding.instance.platformDispatcher.views;
      if (views.isEmpty) return;
      final bottomInset = MediaQueryData.fromView(views.first).viewInsets.bottom;
      if ((bottomInset - _lastBottomInset).abs() < 0.5) return;
      _lastBottomInset = bottomInset;
      if (gFFI.cursorModel.lastKeyboardIsVisible &&
          !gFFI.canvasModel.isMobileCanvasChanged) {
        gFFI.canvasModel.syncMobileSoftKeyboardViewport();
      } else {
        gFFI.canvasModel.updateSize();
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _keepAlive.onLifecycle(state);
    if (state == AppLifecycleState.resumed) {
      trySyncClipboard();
    } else if (state == AppLifecycleState.inactive) {
      inputModel.releaseAllKeys();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      inputModel.releaseAllKeys();
      _softKeyboardInput.refill();
    }
  }

  // For client side
  // When swithing from other app to this app, try to sync clipboard.
  void trySyncClipboard() {
    gFFI.invokeMethod("try_sync_clipboard");
  }

  bool _shouldGateKeyboardForWayland() {
    if (!(isAndroid || isIOS)) return false;
    final pi = gFFI.ffiModel.pi;
    return pi.platform == kPeerPlatformLinux && pi.isWayland;
  }

  void _initWaylandKeyboardGateIfNeeded() {
    if (!mounted) return;
    if (_waylandKeyboardGateInitialized) return;
    if (!_shouldGateKeyboardForWayland()) return;

    _waylandKeyboardGateInitialized = true;

    final allowWaylandKeyboard =
        mainGetPeerBoolOptionSync(widget.id, kPeerOptionAllowWaylandKeyboard);
    if (!shouldShowWaylandKeyboardPrompt(
      connectionId: sessionId.toString(),
      isWaylandPeer: _shouldGateKeyboardForWayland(),
      allowWaylandKeyboardRemembered: allowWaylandKeyboard,
    )) {
      inputModel.keyboardInputAllowed = true;
      return;
    }

    inputModel.keyboardInputAllowed = false;

    // Ensure soft keyboard is not active before user confirms.
    _timer?.cancel();
    _timer = null;
    _openingSoftKeyboard = false;
    _showEdit = false;
    gFFI.invokeMethod("enable_soft_keyboard", false);
    _mobileFocusNode.unfocus();
    _physicalFocusNode.requestFocus();
    setState(() {});
  }

  void _dismissHiddenSoftKeyboardForDialog() {
    _timer?.cancel();
    _timer = null;
    _openingSoftKeyboard = false;
    final hadEdit = _showEdit;
    _showEdit = false;
    _mobileFocusNode.unfocus();
    if (hadEdit && mounted) {
      setState(() {});
    }
  }

  void _prepareHudOverlayInteraction({bool allowSoftKeyboard = false}) {
    _timer?.cancel();
    _timer = null;
    _openingSoftKeyboard = false;
    _hudAllowsSoftKeyboard = allowSoftKeyboard;
    final hadEdit = _showEdit;
    _showEdit = false;
    _mobileFocusNode.unfocus();
    if (allowSoftKeyboard) {
      if (isAndroid) {
        gFFI.invokeMethod("enable_soft_keyboard", true);
      }
    } else if (hadEdit &&
        !gFFI.dialogManager.hasActiveDialog &&
        gFFI.chatModel.chatWindowOverlayEntry == null &&
        gFFI.ffiModel.pi.version.isNotEmpty) {
      _disableAndroidSoftKeyboard();
    }
    if (hadEdit && mounted) {
      setState(() {});
    }
  }

  void _onHudOverlayClosed() {
    if (!_hudAllowsSoftKeyboard) return;
    _hudAllowsSoftKeyboard = false;
    if (shouldMobileDisableAndroidSoftKeyboardOnHide(
          openingSoftKeyboard: _openingSoftKeyboard,
          hasChatOverlay: gFFI.chatModel.chatWindowOverlayEntry != null,
          hasActiveDialog: gFFI.dialogManager.hasActiveDialog,
          hudAllowsSoftKeyboard: false,
          peerReady: gFFI.ffiModel.pi.version.isNotEmpty,
        ) &&
        !_showEdit) {
      _disableAndroidSoftKeyboard(
          isKeyboardVisible: keyboardVisibilityController.isVisible);
    }
  }

  // to-do: It should be better to use transparent color instead of the bgColor.
  // But for now, the transparent color will cause the canvas to be white.
  // I'm sure that the white color is caused by the Overlay widget in BlockableOverlay.
  // But I don't know why and how to fix it.
  Widget emptyOverlay(Color bgColor) => BlockableOverlay(
        /// the Overlay key will be set with _blockableOverlayState in BlockableOverlay
        /// see override build() in [BlockableOverlay]
        state: _blockableOverlayState,
        underlying: Container(
          color: bgColor,
        ),
      );

  void onSoftKeyboardChanged(bool visible) {
    if (!visible) {
      if (_openingSoftKeyboard) {
        return;
      }
      _timer?.cancel();
      _timer = null;
      _showEdit = false;
      _mobileFocusNode.unfocus();
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual, overlays: []);
      // [pi.version.isNotEmpty] -> check ready or not, avoid login without soft-keyboard
      if (shouldMobileDisableAndroidSoftKeyboardOnHide(
        openingSoftKeyboard: false,
        hasChatOverlay: gFFI.chatModel.chatWindowOverlayEntry != null,
        hasActiveDialog: gFFI.dialogManager.hasActiveDialog,
        hudAllowsSoftKeyboard: _hudAllowsSoftKeyboard,
        peerReady: gFFI.ffiModel.pi.version.isNotEmpty,
      )) {
        gFFI.invokeMethod("enable_soft_keyboard", false);
      }
      if (isAndroid &&
          !gFFI.chatModel.inputNode.hasFocus &&
          !gFFI.dialogManager.hasActiveDialog &&
          !_hudAllowsSoftKeyboard) {
        _physicalFocusNode.requestFocus();
      }

      // Workaround for iOS: physical keyboard input fails after virtual keyboard is hidden
      // https://github.com/flutter/flutter/issues/39900
      // https://github.com/rustdesk/rustdesk/discussions/11843#discussioncomment-13499698 - Virtual keyboard issue
      if (isIOS) {
        _iosKeyboardWorkaroundTimer?.cancel();
        _iosKeyboardWorkaroundTimer = Timer(Duration(milliseconds: 100), () {
          if (!mounted ||
              gFFI.chatModel.inputNode.hasFocus ||
              gFFI.dialogManager.hasActiveDialog ||
              _hudAllowsSoftKeyboard) return;
          _physicalFocusNode.unfocus();
          _iosKeyboardWorkaroundTimer = Timer(Duration(milliseconds: 50), () {
            if (!mounted ||
                gFFI.chatModel.inputNode.hasFocus ||
                gFFI.dialogManager.hasActiveDialog ||
                _hudAllowsSoftKeyboard) return;
            _physicalFocusNode.requestFocus();
          });
        });
      }
    } else {
      _iosKeyboardWorkaroundTimer?.cancel();
      _iosKeyboardWorkaroundTimer = null;
      _timer?.cancel();
      if (shouldMobileFocusHiddenSoftKeyboard(
        showEdit: _showEdit,
        hasActiveDialog: gFFI.dialogManager.hasActiveDialog,
        hudAllowsSoftKeyboard: _hudAllowsSoftKeyboard,
      )) {
        _timer = Timer(kMobileDelaySoftKeyboardFocus, () {
          if (!mounted ||
              !shouldMobileFocusHiddenSoftKeyboard(
                showEdit: _showEdit,
                hasActiveDialog: gFFI.dialogManager.hasActiveDialog,
                hudAllowsSoftKeyboard: _hudAllowsSoftKeyboard,
              )) {
            return;
          }
          SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual,
              overlays: SystemUiOverlay.values);
          _mobileFocusNode.requestFocus();
        });
      }
    }
    // update for Scaffold
    setState(() {});
  }

  // Text from the mobile virtual keyboard: single ASCII characters go out as a
  // key; multi-code-unit strings and any non-ASCII character (CJK hanzi,
  // fullwidth punctuation, emoji, etc.) always go through sessionInputString.
  Future<void> _sendSoftKeyboardText(String text) {
    if (!inputModel.keyboardInputAllowed || text.isEmpty) {
      return Future<void>.value();
    }
    if (shouldUseSoftKeyboardInputString(text)) {
      return bind.sessionInputString(sessionId: sessionId, value: text);
    }
    return inputChar(text);
  }

  Future<void> inputChar(String char) async {
    if (!inputModel.keyboardInputAllowed) {
      return;
    }
    if (char == '\n') {
      char = 'VK_RETURN';
    } else if (char == ' ') {
      char = 'VK_SPACE';
    }
    await inputModel.inputKey(char);
  }

  void openKeyboard() {
    final allowWaylandKeyboard =
        mainGetPeerBoolOptionSync(widget.id, kPeerOptionAllowWaylandKeyboard);
    if (shouldShowWaylandKeyboardPrompt(
      connectionId: sessionId.toString(),
      isWaylandPeer: _shouldGateKeyboardForWayland(),
      allowWaylandKeyboardRemembered: allowWaylandKeyboard,
    )) {
      inputModel.keyboardInputAllowed = false;
      showWaylandKeyboardInputWarningDialog(
        id: widget.id,
        connectionId: sessionId.toString(),
        ffi: gFFI,
        onEnable: () async {
          _openKeyboardUnlocked();
        },
      );
      return;
    }
    _openKeyboardUnlocked();
  }

  void _openKeyboardUnlocked() {
    inputModel.keyboardInputAllowed = true;
    _openingSoftKeyboard = true;
    _hudAllowsSoftKeyboard = false;
    gFFI.invokeMethod("enable_soft_keyboard", true);
    // refill first, so that the sentinel trick can work
    _softKeyboardInput.refill();
    setState(() => _showEdit = false);
    _timer?.cancel();
    _timer = Timer(kMobileDelaySoftKeyboard, () {
      if (!mounted ||
          !_openingSoftKeyboard ||
          gFFI.dialogManager.hasActiveDialog) {
        _openingSoftKeyboard = false;
        return;
      }
      // show now, and sleep a while to requestFocus to
      // make sure edit ready, so that keyboard won't show/hide/show/hide happen
      setState(() => _showEdit = true);
      _timer?.cancel();
      _timer = Timer(kMobileDelaySoftKeyboardFocus, () {
        _openingSoftKeyboard = false;
        if (!mounted ||
            !shouldMobileFocusHiddenSoftKeyboard(
              showEdit: _showEdit,
              hasActiveDialog: gFFI.dialogManager.hasActiveDialog,
              hudAllowsSoftKeyboard: _hudAllowsSoftKeyboard,
            )) {
          return;
        }
        SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual,
            overlays: SystemUiOverlay.values);
        _mobileFocusNode.requestFocus();
      });
    });
  }

  Widget _bottomWidget() =>
      _showGestureHelp ? getGestureHelp() : const SizedBox.shrink();

  void _closeKeyboardOrGestureHelp(bool keyboardIsVisible) {
    setState(() {
      if (keyboardIsVisible) {
        _timer?.cancel();
        _timer = null;
        _openingSoftKeyboard = false;
        _showEdit = false;
        gFFI.invokeMethod("enable_soft_keyboard", false);
        _mobileFocusNode.unfocus();
        unawaited(
          SystemChannels.textInput
              .invokeMethod<void>('TextInput.hide')
              .catchError((_) {}),
        );
        SystemChrome.setEnabledSystemUIMode(SystemUiMode.manual, overlays: []);
        _physicalFocusNode.requestFocus();
      } else if (_showGestureHelp) {
        _showGestureHelp = false;
      } else {
        _showBar = !_showBar;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final keyboardIsVisible = _isSoftKeyboardVisible && _showEdit;

    return WillPopScope(
      onWillPop: () async {
        clientClose(sessionId, gFFI);
        return false;
      },
      child: Scaffold(
          bottomNavigationBar: Obx(() => Stack(
                alignment: Alignment.bottomCenter,
                children: [
                  gFFI.ffiModel.pi.isSet.isTrue &&
                          gFFI.ffiModel.waitForFirstImage.isTrue
                      ? emptyOverlay(MyTheme.canvasColor)
                      : () {
                          gFFI.ffiModel.tryShowAndroidActionsOverlay();
                          return Offstage();
                        }(),
                  _bottomWidget(),
                  gFFI.ffiModel.pi.isSet.isFalse
                      ? emptyOverlay(MyTheme.canvasColor)
                      : Offstage(),
                ],
              )),
          body: Stack(
            fit: StackFit.expand,
            children: [
              Obx(
                () => getRawPointerAndKeyBody(Overlay(
                  initialEntries: [
                    OverlayEntry(builder: (context) {
                      return Container(
                        color: kColorCanvas,
                        child: isWebDesktop
                            ? getBodyForDesktopWithListener()
                            : SafeArea(
                                child: OrientationBuilder(
                                    builder: (ctx, orientation) {
                                  if (_currentOrientation != orientation) {
                                    Timer(const Duration(milliseconds: 200),
                                        () {
                                      if (!mounted) return;
                                      gFFI.dialogManager
                                          .resetMobileActionsOverlay(ffi: gFFI);
                                      _currentOrientation = orientation;
                                      gFFI.canvasModel.updateViewStyle();
                                    });
                                  }
                                  return Container(
                                    color: MyTheme.canvasColor,
                                    child: inputModel.isPhysicalMouse.value
                                        ? getBodyForMobile()
                                        : RawTouchGestureDetectorRegion(
                                            child: getBodyForMobile(),
                                            ffi: gFFI,
                                          ),
                                  );
                                }),
                              ),
                      );
                    })
                  ],
                )),
              ),
              MobileHudOverlay(
                id: widget.id,
                ffi: gFFI,
                expanded: _showBar,
                keyboardVisible: keyboardIsVisible,
                gestureHelpVisible: _showGestureHelp,
                screenRotation: _screenRotation,
                onToggleExpanded: () => setState(() => _showBar = !_showBar),
                onOpenKeyboard: openKeyboard,
                onCloseKeyboardOrGestureHelp: () =>
                    _closeKeyboardOrGestureHelp(keyboardIsVisible),
                onToggleGestureHelp: () =>
                    setState(() => _showGestureHelp = !_showGestureHelp),
                onToggleTouchMode: () {
                  gFFI.ffiModel.toggleTouchMode();
                  final v = gFFI.ffiModel.touchMode ? 'Y' : 'N';
                  bind.mainSetLocalOption(key: kOptionTouchMode, value: v);
                  if (gFFI.ffiModel.touchMode) {
                    gFFI.inputModel.setRelativeMouseMode(false);
                  }
                  setState(() {});
                },
                onTwoFingerScrollChanged: (v) {
                  gFFI.ffiModel.setTwoFingerScroll(v);
                  bind.mainSetLocalOption(
                      key: kOptionTwoFingerScroll, value: v ? 'Y' : 'N');
                  setState(() {});
                },
                onOpenTextChat: () => onPressedTextChat(widget.id),
                onRequestRotateSheet: () {
                  if (mounted) {
                    unawaited(
                      _screenRotation.toggle(MediaQuery.orientationOf(context)),
                    );
                  }
                },
                onRequestDisconnect: () async {
                  if (allowAskForNoteAtEndOfConnection(gFFI, true)) {
                    if (await showConnEndAuditDialogCloseCanceled(ffi: gFFI)) {
                      return;
                    }
                  }
                  closeConnection();
                },
                onPrepareOverlayInteraction: _prepareHudOverlayInteraction,
                onOverlayInteractionClosed: _onHudOverlayClosed,
              ),
            ],
          )),
    );
  }

  bool _handleLocalKeyEvent(KeyEvent event) => handleMobileLocalKeyEvent(event,
      remoteFocused: _physicalFocusNode.hasPrimaryFocus, inputModel: inputModel);

  Widget getRawPointerAndKeyBody(Widget child) {
    final ffiModel = Provider.of<FfiModel>(context);
    return RawPointerMouseRegion(
      cursor: ffiModel.keyboard ? SystemMouseCursors.none : MouseCursor.defer,
      inputModel: inputModel,
      // Disable RawKeyFocusScope before the connecting is established.
      // The "Delete" key on the soft keyboard may be grabbed when inputting the password dialog.
      child: gFFI.ffiModel.pi.isSet.isTrue
          ? RawKeyFocusScope(
              focusNode: _physicalFocusNode,
              inputModel: inputModel,
              child: child)
          : child,
    );
  }

  Widget getBottomAppBar() {
    final ffiModel = Provider.of<FfiModel>(context);
    return BottomAppBar(
      elevation: 10,
      color: MyTheme.accent,
      child: Row(
        mainAxisSize: MainAxisSize.max,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: <Widget>[
          Expanded(
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                  children: <Widget>[
                        IconButton(
                          color: Colors.white,
                          icon: Icon(Icons.clear),
                          onPressed: () {
                            clientClose(sessionId, gFFI);
                          },
                        ),
                        IconButton(
                          color: Colors.white,
                          icon: Icon(Icons.tv),
                          onPressed: () {
                            setState(() => _showEdit = false);
                            showOptions(context, widget.id, gFFI.dialogManager);
                          },
                        ),
                        if (isMobile)
                          MobileScreenRotationButton(
                            controller: _screenRotation,
                            translate: translate,
                          ),
                      ] +
                      (isWebDesktop || ffiModel.viewOnly || !ffiModel.keyboard
                          ? []
                          : gFFI.ffiModel.isPeerAndroid
                              ? [
                                  IconButton(
                                      color: Colors.white,
                                      icon: Icon(Icons.keyboard),
                                      onPressed: openKeyboard),
                                  IconButton(
                                    color: Colors.white,
                                    icon: const Icon(Icons.build),
                                    onPressed: () => gFFI.dialogManager
                                        .toggleMobileActionsOverlay(ffi: gFFI),
                                  )
                                ]
                              : [
                                  IconButton(
                                      color: Colors.white,
                                      icon: Icon(Icons.keyboard),
                                      onPressed: openKeyboard),
                                  IconButton(
                                    color: Colors.white,
                                    icon: Icon(gFFI.ffiModel.touchMode
                                        ? Icons.touch_app
                                        : Icons.mouse),
                                    onPressed: () => setState(
                                        () => _showGestureHelp = !_showGestureHelp),
                                  ),
                                  if (gFFI.ffiModel.pi.platform ==
                                          kPeerPlatformMacOS ||
                                      gFFI.ffiModel.pi.platform ==
                                          kPeerPlatformWindows)
                                    _buildMobileDesktopSwitcher(
                                      gFFI.ffiModel.pi.platform ==
                                          kPeerPlatformMacOS,
                                    ),
                                ]) +
                      (isWeb
                          ? []
                          : <Widget>[
                              futureBuilder(
                                  future: gFFI.invokeMethod(
                                      "get_value", "KEY_IS_SUPPORT_VOICE_CALL"),
                                  hasData: (isSupportVoiceCall) => IconButton(
                                        color: Colors.white,
                                        icon: isAndroid && isSupportVoiceCall
                                            ? SvgPicture.asset('assets/chat.svg',
                                                colorFilter: ColorFilter.mode(
                                                    Colors.white, BlendMode.srcIn))
                                            : Icon(Icons.message),
                                        onPressed: () =>
                                            isAndroid && isSupportVoiceCall
                                                ? showChatOptions(widget.id)
                                                : onPressedTextChat(widget.id),
                                      ))
                            ]) +
                      [
                        IconButton(
                          color: Colors.white,
                          icon: Icon(Icons.more_vert),
                          onPressed: () {
                            setState(() => _showEdit = false);
                            showActions(widget.id);
                          },
                        ),
                      ]),
            ),
          ),
          Obx(() => IconButton(
                color: Colors.white,
                icon: Icon(Icons.expand_more),
                onPressed: gFFI.ffiModel.waitForFirstImage.isTrue
                    ? null
                    : () {
                        setState(() => _showBar = !_showBar);
                      },
              )),
        ],
      ),
    );
  }

  bool get showCursorPaint =>
      !gFFI.ffiModel.isPeerAndroid &&
      !gFFI.canvasModel.cursorEmbedded &&
      !gFFI.inputModel.relativeMouseMode.value;

  void _sendVirtualDesktopKey(String keyName) {
    bind.sessionInputKey(
      sessionId: sessionId,
      name: keyName,
      down: true,
      press: false,
      alt: false,
      ctrl: false,
      shift: false,
      command: false,
    );
  }

  Widget _buildMobileDesktopSwitcher(bool isMac) {
    Widget item(IconData icon, String tooltip, String keyName) {
      return Tooltip(
        message: tooltip,
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: () => _sendVirtualDesktopKey(keyName),
          child: SizedBox(
            width: 34,
            height: 34,
            child: Icon(icon, size: 20, color: Colors.white),
          ),
        ),
      );
    }

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 4),
      padding: const EdgeInsets.symmetric(horizontal: 2),
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.14),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          item(
            Icons.chevron_left,
            translate('Previous desktop'),
            'DESKTOP_PREV',
          ),
          item(
            Icons.grid_view_rounded,
            translate(isMac ? 'Mission Control' : 'Task View'),
            'DESKTOP_OVERVIEW',
          ),
          item(
            Icons.chevron_right,
            translate('Next desktop'),
            'DESKTOP_NEXT',
          ),
        ],
      ),
    );
  }

  Widget getBodyForMobile() {
    return Container(
        color: MyTheme.canvasColor,
        child: Stack(children: () {
          final paints = [
            ImagePaint(ffiModel: gFFI.ffiModel),
            Positioned(
              top: 10,
              right: 10,
              child: QualityMonitor(gFFI.qualityMonitorModel),
            ),
            SizedBox(
              width: 0,
              height: 0,
              child: !_showEdit
                  ? Container()
                  : TextFormField(
                      textInputAction: TextInputAction.newline,
                      autocorrect: false,
                      // Flutter 3.16.9 Android.
                      // `enableSuggestions` causes secure keyboard to be shown.
                      // https://github.com/flutter/flutter/issues/139143
                      // https://github.com/flutter/flutter/issues/146540
                      // enableSuggestions: false,
                      autofocus: true,
                      focusNode: _mobileFocusNode,
                      maxLines: null,
                      controller: _textController,
                      // trick way to make backspace work always
                      keyboardType: TextInputType.multiline,
                      // `onChanged` may be called depending on the input method if this widget is wrapped in
                      // `Focus(onKeyEvent: ..., child: ...)`
                      // For `Backspace` button in the soft keyboard:
                      // en/fr input method:
                      //      1. The button will not trigger `onKeyEvent` if the text field is not empty.
                      //      2. The button will trigger `onKeyEvent` if the text field is empty.
                      // ko/zh/ja input method: the button will trigger `onKeyEvent`
                      //                     and the event will not popup if `KeyEventResult.handled` is returned.
                      //
                      // The input is taken from `_textController`, see
                      // `_softKeyboardInput`.
                    ).workaroundFreezeLinuxMint(),
            ),
          ];
          if (showCursorPaint) {
            paints.add(CursorPaint(widget.id));
          }
          if (gFFI.ffiModel.touchMode) {
            paints.add(FloatingMouse(
              ffi: gFFI,
            ));
          } else {
            paints.add(FloatingMouseWidgets(
              ffi: gFFI,
            ));
          }
          paints.add(
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              child: Obx(() {
                final chatKeyboardRequested =
                    gFFI.chatModel.softKeyboardRequested.value;
                final kbVisible = _isSoftKeyboardVisible &&
                    (_showEdit || chatKeyboardRequested);
                return KeyHelpTools(
                  keyboardIsVisible: kbVisible,
                  showGestureHelp: _showGestureHelp,
                  onCloseKeyboard: () => _closeKeyboardOrGestureHelp(kbVisible),
                );
              }),
            ),
          );
          return paints;
        }()));
  }

  Widget getBodyForDesktopWithListener() {
    final ffiModel = Provider.of<FfiModel>(context);
    var paints = <Widget>[ImagePaint(ffiModel: ffiModel)];
    if (showCursorPaint) {
      final cursor = bind.sessionGetToggleOptionSync(
          sessionId: sessionId, arg: 'show-remote-cursor');
      if (ffiModel.keyboard || cursor) {
        paints.add(CursorPaint(widget.id));
      }
    }
    return Container(
        color: MyTheme.canvasColor, child: Stack(children: paints));
  }

  List<TTextMenu> _getMobileActionMenus() {
    if (gFFI.ffiModel.pi.platform != kPeerPlatformAndroid ||
        !gFFI.ffiModel.keyboard) {
      return [];
    }
    final enabled = versionCmp(gFFI.ffiModel.pi.version, '1.2.7') >= 0;
    if (!enabled) return [];
    return [
      TTextMenu(
        child: Text(translate('Back')),
        onPressed: () => gFFI.inputModel.onMobileBack(),
      ),
      TTextMenu(
        child: Text(translate('Home')),
        onPressed: () => gFFI.inputModel.onMobileHome(),
      ),
      TTextMenu(
        child: Text(translate('Apps')),
        onPressed: () => gFFI.inputModel.onMobileApps(),
      ),
      TTextMenu(
        child: Text(translate('Volume up')),
        onPressed: () => gFFI.inputModel.onMobileVolumeUp(),
      ),
      TTextMenu(
        child: Text(translate('Volume down')),
        onPressed: () => gFFI.inputModel.onMobileVolumeDown(),
      ),
      TTextMenu(
        child: Text(translate('Power')),
        onPressed: () => gFFI.inputModel.onMobilePower(),
      ),
    ];
  }

  void showActions(String id) async {
    final size = MediaQuery.of(context).size;
    final x = 120.0;
    final y = size.height;
    final mobileActionMenus = _getMobileActionMenus();
    final menus = [
      if (isMobile)
        TTextMenu(
          child: Text(translate('Rotate screen')),
          onPressed: () {
            if (mounted) {
              unawaited(
                showMobileScreenOrientationSheet(
                  context,
                  controller: _screenRotation,
                  translate: translate,
                ),
              );
            }
          },
        ),
      ...toolbarControls(context, id, gFFI),
    ];

    final List<PopupMenuEntry<int>> more = [
      ...mobileActionMenus
          .asMap()
          .entries
          .map((e) =>
              PopupMenuItem<int>(child: e.value.getChild(), value: e.key))
          .toList(),
      if (mobileActionMenus.isNotEmpty) PopupMenuDivider(),
      ...menus
          .asMap()
          .entries
          .map((e) => PopupMenuItem<int>(
              child: e.value.getChild(),
              value: e.key + mobileActionMenus.length))
          .toList(),
    ];
    () async {
      var index = await showMenu(
        context: context,
        position: RelativeRect.fromLTRB(x, y, x, y),
        items: more,
        elevation: 8,
      );
      if (index != null) {
        if (index < mobileActionMenus.length) {
          mobileActionMenus[index].onPressed?.call();
        } else if (index < mobileActionMenus.length + more.length) {
          menus[index - mobileActionMenus.length].onPressed?.call();
        }
      }
    }();
  }

  onPressedTextChat(String id, {bool requestSoftKeyboard = true}) {
    if (gFFI.chatModel.chatWindowOverlayEntry == null) {
      setState(() => _showEdit = false);
    }
    gFFI.chatModel.changeCurrentKey(MessageKey(id, ChatModel.clientModeID));
    gFFI.chatModel.toggleChatOverlay(requestSoftKeyboard: requestSoftKeyboard);
  }

  showChatOptions(String id) async {
    onPressVoiceCall() => bind.sessionRequestVoiceCall(sessionId: sessionId);
    onPressEndVoiceCall() => bind.sessionCloseVoiceCall(sessionId: sessionId);

    makeTextMenu(String label, Widget icon, VoidCallback onPressed,
            {TextStyle? labelStyle}) =>
        TTextMenu(
          child: Text(translate(label), style: labelStyle),
          trailingIcon: Transform.scale(
            scale: (isDesktop || isWebDesktop) ? 0.8 : 1,
            child: IgnorePointer(
              child: IconButton(
                onPressed: null,
                icon: icon,
              ),
            ),
          ),
          onPressed: onPressed,
        );

    final isInVoice = [
      VoiceCallStatus.waitingForResponse,
      VoiceCallStatus.connected
    ].contains(gFFI.chatModel.voiceCallStatus.value);
    final menus = [
      makeTextMenu('Text chat', Icon(Icons.message, color: MyTheme.accent),
          () => onPressedTextChat(widget.id)),
      isInVoice
          ? makeTextMenu(
              'End voice call',
              SvgPicture.asset(
                'assets/call_wait.svg',
                colorFilter:
                    ColorFilter.mode(Colors.redAccent, BlendMode.srcIn),
              ),
              onPressEndVoiceCall,
              labelStyle: TextStyle(color: Colors.redAccent))
          : makeTextMenu(
              'Voice call',
              SvgPicture.asset(
                'assets/call_wait.svg',
                colorFilter: ColorFilter.mode(MyTheme.accent, BlendMode.srcIn),
              ),
              onPressVoiceCall),
    ];

    final menuItems = menus
        .asMap()
        .entries
        .map((e) => PopupMenuItem<int>(child: e.value.getChild(), value: e.key))
        .toList();
    Future.delayed(Duration.zero, () async {
      final size = MediaQuery.of(context).size;
      final x = 120.0;
      final y = size.height;
      var index = await showMenu(
        context: context,
        position: RelativeRect.fromLTRB(x, y, x, y),
        items: menuItems,
        elevation: 8,
      );
      if (index != null && index < menus.length) {
        menus[index].onPressed?.call();
      }
    });
  }

  /// aka changeTouchMode
  Widget getGestureHelp() {
    return Theme(
      data: ThemeData.dark(),
      child: Builder(builder: (context) {
        final palette = HudSurfacePalette.dark;
        final maxH = MediaQuery.sizeOf(context).height * 0.66;
        return ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxH),
          child: HudGlassSurface(
            level: HudSurfaceLevel.glassStrong,
            borderRadius:
                const BorderRadius.vertical(top: Radius.circular(24)),
            child: Material(
              type: MaterialType.transparency,
              child: SafeArea(
                top: false,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Container(
                      width: 38,
                      height: 5,
                      margin: const EdgeInsets.only(top: 8, bottom: 2),
                      decoration: BoxDecoration(
                        color: palette.track,
                        borderRadius: BorderRadius.circular(999),
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.fromLTRB(16, 6, 12, 10),
                      decoration: BoxDecoration(
                        border: Border(
                          bottom: BorderSide(color: palette.border),
                        ),
                      ),
                      child: Row(
                        children: [
                          Container(
                            width: 32,
                            height: 32,
                            decoration: BoxDecoration(
                              color: palette.subtleFill,
                              borderRadius:
                                  BorderRadius.circular(HudTokens.radiusMd),
                            ),
                            child: Icon(
                              Icons.touch_app_outlined,
                              size: 16,
                              color: palette.fg,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              translate('Gesture help'),
                              style: TextStyle(
                                color: palette.fg,
                                fontSize: 14,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          IconButton(
                            tooltip: translate('Close'),
                            iconSize: 16,
                            padding: EdgeInsets.zero,
                            constraints: const BoxConstraints(
                              minWidth: 28,
                              minHeight: 28,
                            ),
                            onPressed: () => _closeKeyboardOrGestureHelp(false),
                            icon: Icon(Icons.close, color: palette.faintFg),
                          ),
                        ],
                      ),
                    ),
                    Flexible(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.symmetric(vertical: 8),
                        child: GestureHelp(
                          touchMode: gFFI.ffiModel.touchMode,
                          onTouchModeChange: (t) {
                            gFFI.ffiModel.toggleTouchMode();
                            final v = gFFI.ffiModel.touchMode ? 'Y' : 'N';
                            bind.mainSetLocalOption(
                                key: kOptionTouchMode, value: v);
                            setState(() {});
                          },
                          virtualMouseMode: gFFI.ffiModel.virtualMouseMode,
                          inputModel: gFFI.inputModel,
                          twoFingerScroll: gFFI.ffiModel.twoFingerScroll,
                          onTwoFingerScrollChange: (v) {
                            gFFI.ffiModel.setTwoFingerScroll(v);
                            bind.mainSetLocalOption(
                                key: kOptionTwoFingerScroll,
                                value: v ? 'Y' : 'N');
                            setState(() {});
                          },
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      }),
    );
  }

  // * Currently mobile does not enable map mode
  // void changePhysicalKeyboardInputMode() async {
  //   var current = await bind.sessionGetKeyboardMode(id: widget.id) ?? "legacy";
  //   gFFI.dialogManager.show((setState, close) {
  //     void setMode(String? v) async {
  //       await bind.sessionSetKeyboardMode(id: widget.id, value: v ?? "");
  //       setState(() => current = v ?? '');
  //       Future.delayed(Duration(milliseconds: 300), close);
  //     }
  //
  //     return CustomAlertDialog(
  //         title: Text(translate('Physical Keyboard Input Mode')),
  //         content: Column(mainAxisSize: MainAxisSize.min, children: [
  //           getRadio('Legacy mode', 'legacy', current, setMode),
  //           getRadio('Map mode', 'map', current, setMode),
  //         ]));
  //   }, clickMaskDismiss: true);
  // }
}

enum _KeyHelpPanel { none, fn, more }

class KeyHelpTools extends StatefulWidget {
  final bool keyboardIsVisible;
  final bool showGestureHelp;
  final VoidCallback? onCloseKeyboard;

  bool get requestShow => keyboardIsVisible && !showGestureHelp;

  const KeyHelpTools({
    Key? key,
    required this.keyboardIsVisible,
    required this.showGestureHelp,
    this.onCloseKeyboard,
  }) : super(key: key);

  @override
  State<KeyHelpTools> createState() => _KeyHelpToolsState();
}

class _KeyHelpToolsState extends State<KeyHelpTools> {
  _KeyHelpPanel _panel = _KeyHelpPanel.none;
  bool _pin = false;
  final _key = GlobalKey();
  Rect? _lastReportedRect;
  bool? _lastReportedKeyboardVisible;

  InputModel get inputModel => gFFI.inputModel;

  @override
  void dispose() {
    if (_lastReportedRect != null || _lastReportedKeyboardVisible == true) {
      gFFI.cursorModel.keyHelpToolsVisibilityChanged(null, false);
    }
    super.dispose();
  }

  void _reportVisibility(Rect? rect, bool keyboardVisible) {
    if (_lastReportedRect == rect &&
        _lastReportedKeyboardVisible == keyboardVisible) {
      return;
    }
    final prevHeight = _lastReportedRect?.height;
    _lastReportedRect = rect;
    _lastReportedKeyboardVisible = keyboardVisible;
    gFFI.cursorModel.keyHelpToolsVisibilityChanged(rect, keyboardVisible);
    if (rect != null &&
        prevHeight != null &&
        (rect.height - prevHeight).abs() >= 0.5 &&
        keyboardVisible &&
        !gFFI.canvasModel.isMobileCanvasChanged) {
      gFFI.canvasModel.syncMobileSoftKeyboardViewport();
    }
  }

  void _updateRect() {
    if (!mounted) return;
    final renderObject = _key.currentContext?.findRenderObject();
    if (renderObject is RenderBox && renderObject.hasSize) {
      final size = renderObject.size;
      final pos = renderObject.localToGlobal(Offset.zero);
      _reportVisibility(
        Rect.fromLTWH(pos.dx, pos.dy, size.width, size.height),
        widget.keyboardIsVisible,
      );
    }
  }

  Widget _keycap({
    required HudSurfacePalette palette,
    String? label,
    IconData? icon,
    String? tooltip,
    bool active = false,
    double minWidth = 38,
    double height = 32,
    double? hitHeight,
    double iconSize = 16,
    required VoidCallback onTap,
  }) {
    final pill = AnimatedContainer(
      duration: HudTokens.fast,
      height: height,
      constraints: BoxConstraints(minWidth: minWidth),
      padding: const EdgeInsets.symmetric(horizontal: 8),
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: active ? palette.accent : palette.hoverFill,
        borderRadius: BorderRadius.circular(HudTokens.radiusSm),
        border: Border.all(
          color: active ? Colors.transparent : palette.border,
        ),
      ),
      child: icon != null
          ? Icon(
              icon,
              size: iconSize,
              color: active ? Colors.white : palette.fg,
            )
          : Text(
              label ?? '',
              maxLines: 1,
              style: TextStyle(
                color: active ? Colors.white : palette.fg,
                fontSize: 12,
                fontWeight: FontWeight.w600,
                fontFamily: HudTokens.monoFamily,
              ),
            ),
    );
    final child = Material(
      type: MaterialType.transparency,
      child: InkWell(
        borderRadius: BorderRadius.circular(HudTokens.radiusSm),
        onTap: onTap,
        child: hitHeight != null
            ? ConstrainedBox(
                constraints: BoxConstraints(
                  minWidth: minWidth,
                  minHeight: hitHeight,
                ),
                child: Center(child: pill),
              )
            : pill,
      ),
    );
    if (tooltip != null && tooltip.isNotEmpty) {
      return Tooltip(message: tooltip, child: child);
    }
    return child;
  }

  @override
  Widget build(BuildContext context) {
    final keyboard = HardwareKeyboard.instance;
    // Keep touch selections visible without physical modifiers opening the bar.
    final hasTouchModifier = (inputModel.ctrl && !keyboard.isControlPressed) ||
        (inputModel.alt && !keyboard.isAltPressed) ||
        (inputModel.shift && !keyboard.isShiftPressed) ||
        (inputModel.command && !keyboard.isMetaPressed);
    if (widget.showGestureHelp && !widget.keyboardIsVisible) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _reportVisibility(null, widget.keyboardIsVisible);
      });
      return const Offstage();
    }
    if (!_pin && !hasTouchModifier && !widget.requestShow) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _reportVisibility(null, widget.keyboardIsVisible);
      });
      return const Offstage();
    }

    final pi = gFFI.ffiModel.pi;
    final isMac = pi.platform == kPeerPlatformMacOS;
    final isWin = pi.platform == kPeerPlatformWindows;
    final isLinux = pi.platform == kPeerPlatformLinux;
    final palette = HudSurfacePalette.dark;
    final superLabel = isMac ? 'Cmd' : (isLinux ? 'Super' : 'Win');

    final primaryKeys = <Widget>[
      _keycap(
        palette: palette,
        label: 'Ctrl',
        minWidth: 42,
        active: inputModel.ctrl,
        onTap: () => setState(() => inputModel.ctrl = !inputModel.ctrl),
      ),
      _keycap(
        palette: palette,
        label: 'Alt',
        minWidth: 38,
        active: inputModel.alt,
        onTap: () => setState(() => inputModel.alt = !inputModel.alt),
      ),
      _keycap(
        palette: palette,
        label: 'Shift',
        minWidth: 48,
        active: inputModel.shift,
        onTap: () => setState(() => inputModel.shift = !inputModel.shift),
      ),
      _keycap(
        palette: palette,
        label: superLabel,
        minWidth: 42,
        active: inputModel.command,
        onTap: () => setState(() => inputModel.command = !inputModel.command),
      ),
      _keycap(
        palette: palette,
        label: 'Esc',
        onTap: () => inputModel.inputKey('VK_ESCAPE'),
      ),
      _keycap(
        palette: palette,
        label: 'Tab',
        onTap: () => inputModel.inputKey('VK_TAB'),
      ),
      _keycap(
        palette: palette,
        icon: Icons.arrow_upward,
        minWidth: 34,
        onTap: () => inputModel.inputKey('VK_UP'),
      ),
      _keycap(
        palette: palette,
        icon: Icons.arrow_downward,
        minWidth: 34,
        onTap: () => inputModel.inputKey('VK_DOWN'),
      ),
      _keycap(
        palette: palette,
        icon: Icons.arrow_back,
        minWidth: 34,
        onTap: () => inputModel.inputKey('VK_LEFT'),
      ),
      _keycap(
        palette: palette,
        icon: Icons.arrow_forward,
        minWidth: 34,
        onTap: () => inputModel.inputKey('VK_RIGHT'),
      ),
      _keycap(
        palette: palette,
        label: 'Del',
        onTap: () => inputModel.inputKey('VK_DELETE'),
      ),
    ];

    List<Widget>? secondaryKeys;
    if (_panel == _KeyHelpPanel.fn) {
      secondaryKeys = [
        for (var i = 1; i <= 12; i++)
          _keycap(
            palette: palette,
            label: 'F$i',
            minWidth: 36,
            onTap: () => inputModel.inputKey('VK_F$i'),
          ),
      ];
    } else if (_panel == _KeyHelpPanel.more) {
      secondaryKeys = [
        _keycap(
          palette: palette,
          icon: Icons.push_pin_outlined,
          tooltip: translate('Pin Toolbar'),
          minWidth: 34,
          active: _pin,
          onTap: () => setState(() => _pin = !_pin),
        ),
        _keycap(
          palette: palette,
          label: 'Home',
          onTap: () => inputModel.inputKey('VK_HOME'),
        ),
        _keycap(
          palette: palette,
          label: 'End',
          onTap: () => inputModel.inputKey('VK_END'),
        ),
        _keycap(
          palette: palette,
          label: 'PgUp',
          onTap: () => inputModel.inputKey('VK_PRIOR'),
        ),
        _keycap(
          palette: palette,
          label: 'PgDn',
          onTap: () => inputModel.inputKey('VK_NEXT'),
        ),
        _keycap(
          palette: palette,
          label: 'Ins',
          onTap: () => inputModel.inputKey('VK_INSERT'),
        ),
        _keycap(
          palette: palette,
          label: 'Enter',
          onTap: () => inputModel.inputKey('VK_ENTER'),
        ),
        _keycap(
          palette: palette,
          label: isMac ? 'Cmd+C' : 'Ctrl+C',
          onTap: () => sendPrompt(isMac, 'VK_C'),
        ),
        _keycap(
          palette: palette,
          label: isMac ? 'Cmd+V' : 'Ctrl+V',
          onTap: () => sendPrompt(isMac, 'VK_V'),
        ),
        _keycap(
          palette: palette,
          label: isMac ? 'Cmd+S' : 'Ctrl+S',
          onTap: () => sendPrompt(isMac, 'VK_S'),
        ),
        if (isWin || isLinux) ...[
          _keycap(
            palette: palette,
            label: 'PrtScr',
            onTap: () => inputModel.inputKey('VK_SNAPSHOT'),
          ),
          _keycap(
            palette: palette,
            label: 'ScrLk',
            onTap: () => inputModel.inputKey('VK_SCROLL'),
          ),
          _keycap(
            palette: palette,
            label: 'Pause',
            onTap: () => inputModel.inputKey('VK_PAUSE'),
          ),
          _keycap(
            palette: palette,
            label: 'Menu',
            onTap: () => inputModel.inputKey('Apps'),
          ),
        ],
      ];
    }

    final mediaQuery = MediaQuery.of(context);
    final isLandscape = mediaQuery.orientation == Orientation.landscape;
    final barPadding = computeKeyHelpBarPadding(
      isLandscape: isLandscape,
      viewPadding: mediaQuery.viewPadding,
      viewInsets: mediaQuery.viewInsets,
      systemGestureInsets: mediaQuery.systemGestureInsets,
    );

    WidgetsBinding.instance.addPostFrameCallback((_) => _updateRect());

    return Theme(
      data: ThemeData.dark(),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () {},
        child: Container(
          key: _key,
          child: HudGlassSurface(
          level: HudSurfaceLevel.glassStrong,
          borderRadius: BorderRadius.zero,
          elevated: false,
          padding: barPadding,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (secondaryKeys != null)
                Container(
                  height: 42,
                  decoration: BoxDecoration(
                    border: Border(
                      bottom: BorderSide(color: palette.border),
                    ),
                  ),
                  child: SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        for (var i = 0; i < secondaryKeys.length; i++) ...[
                          if (i > 0) const SizedBox(width: 5),
                          secondaryKeys[i],
                        ],
                      ],
                    ),
                  ),
                ),
              SizedBox(
                height: 48,
                child: Row(
                  children: [
                    Expanded(
                      child: SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            for (var i = 0; i < primaryKeys.length; i++) ...[
                              if (i > 0) const SizedBox(width: 5),
                              primaryKeys[i],
                            ],
                          ],
                        ),
                      ),
                    ),
                    Container(
                      width: 1,
                      height: 22,
                      margin: const EdgeInsets.symmetric(horizontal: 6),
                      color: palette.border,
                    ),
                    _keycap(
                      palette: palette,
                      label: 'Fn',
                      minWidth: 36,
                      hitHeight: 48,
                      active: _panel == _KeyHelpPanel.fn,
                      onTap: () => setState(() {
                        _panel = _panel == _KeyHelpPanel.fn
                            ? _KeyHelpPanel.none
                            : _KeyHelpPanel.fn;
                      }),
                    ),
                    const SizedBox(width: 5),
                    _keycap(
                      palette: palette,
                      icon: Icons.more_horiz,
                      tooltip: translate('More'),
                      minWidth: 36,
                      hitHeight: 48,
                      active: _panel == _KeyHelpPanel.more,
                      onTap: () => setState(() {
                        _panel = _panel == _KeyHelpPanel.more
                            ? _KeyHelpPanel.none
                            : _KeyHelpPanel.more;
                      }),
                    ),
                    if (widget.keyboardIsVisible || _pin) ...[
                      const SizedBox(width: 6),
                      _keycap(
                        palette: palette,
                        icon: Icons.keyboard_hide_outlined,
                        tooltip: translate('Hide keyboard'),
                        minWidth: isLandscape ? 52 : 44,
                        height: 36,
                        hitHeight: 48,
                        iconSize: 18,
                        onTap: () {
                          if (widget.keyboardIsVisible) {
                            widget.onCloseKeyboard?.call();
                          } else {
                            setState(() {
                              _pin = false;
                              _panel = _KeyHelpPanel.none;
                            });
                          }
                        },
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    ),
    );
  }
}

class ImagePaint extends StatelessWidget {
  final FfiModel ffiModel;
  ImagePaint({Key? key, required this.ffiModel}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    final m = Provider.of<ImageModel>(context);
    final c = Provider.of<CanvasModel>(context);
    var s = c.scale;
    if (ffiModel.isPeerLinux) {
      final displays = ffiModel.pi.getCurDisplays();
      if (displays.isNotEmpty) {
        s = s / displays[0].scale;
      }
    }
    final adjust = c.getAdjustY();
    return CustomPaint(
      painter: ImagePainter(
          image: m.image, x: c.x / s, y: (c.y + adjust) / s, scale: s),
    );
  }
}

class CursorPaint extends StatelessWidget {
  late final String id;
  CursorPaint(this.id);

  @override
  Widget build(BuildContext context) {
    final m = Provider.of<CursorModel>(context);
    final c = Provider.of<CanvasModel>(context);
    final ffiModel = Provider.of<FfiModel>(context);
    final s = c.scale;
    double hotx = m.hotx;
    double hoty = m.hoty;
    var image = m.image;
    if (image == null) {
      if (preDefaultCursor.image != null) {
        image = preDefaultCursor.image;
        hotx = preDefaultCursor.image!.width / 2;
        hoty = preDefaultCursor.image!.height / 2;
      }
    }
    if (preForbiddenCursor.image != null &&
        !ffiModel.viewOnly &&
        !ffiModel.keyboard &&
        !ShowRemoteCursorState.find(id).value) {
      image = preForbiddenCursor.image;
      hotx = preForbiddenCursor.image!.width / 2;
      hoty = preForbiddenCursor.image!.height / 2;
    }
    if (image == null) {
      return Offstage();
    }

    final minSize = 12.0;
    double mins =
        minSize / (image.width > image.height ? image.width : image.height);
    double factor = 1.0;
    if (s < mins) {
      factor = s / mins;
    }
    final s2 = s < mins ? mins : s;
    final adjust = c.getAdjustY();
    return CustomPaint(
      painter: ImagePainter(
          image: image,
          x: (m.x - hotx) * factor + c.x / s2,
          y: (m.y - hoty) * factor + (c.y + adjust) / s2,
          scale: s2),
    );
  }
}

void showOptions(
    BuildContext context, String id, OverlayDialogManager dialogManager) async {
  var displays = <Widget>[];
  final pi = gFFI.ffiModel.pi;
  final image = gFFI.ffiModel.getConnectionImageText();
  if (image != null) {
    displays.add(Padding(padding: const EdgeInsets.only(top: 8), child: image));
  }
  final privacyModeState = PrivacyModeState.find(id);
  if (pi.displays.length > 1 &&
      pi.currentDisplay != kAllDisplayValue &&
      (privacyModeState.isEmpty ||
          allowDisplaySwitchInPrivacyMode(pi, privacyModeState.value))) {
    final cur = pi.currentDisplay;
    final children = <Widget>[];
    final isDarkTheme = MyTheme.currentThemeMode() == ThemeMode.dark;
    final numColorSelected = Colors.white;
    final numColorUnselected = isDarkTheme ? Colors.grey : Colors.black87;
    // We can't use `Theme.of(context).primaryColor` here, the color is:
    // - light theme: 0xff2196f3 (Colors.blue)
    // - dark theme: 0xff212121 (the canvas color?)
    final numBgSelected =
        Theme.of(context).colorScheme.primary.withOpacity(0.6);
    for (var i = 0; i < pi.displays.length; ++i) {
      children.add(InkWell(
          onTap: () {
            if (i == cur) return;
            openMonitorInTheSameTab(i, gFFI, pi);
            gFFI.dialogManager.dismissAll();
          },
          child: Ink(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                  border: Border.all(color: Theme.of(context).hintColor),
                  borderRadius: BorderRadius.circular(2),
                  color: i == cur ? numBgSelected : null),
              child: Center(
                  child: Text((i + 1).toString(),
                      style: TextStyle(
                          color:
                              i == cur ? numColorSelected : numColorUnselected,
                          fontWeight: FontWeight.bold))))));
    }
    displays.add(Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Wrap(
          alignment: WrapAlignment.center,
          spacing: 8,
          children: children,
        )));
  }
  if (displays.isNotEmpty) {
    displays.add(const Divider(color: MyTheme.border));
  }

  List<TRadioMenu<String>> viewStyleRadios =
      await toolbarViewStyle(context, id, gFFI);
  List<TRadioMenu<String>> imageQualityRadios =
      await toolbarImageQuality(context, id, gFFI);
  List<TRadioMenu<String>> codecRadios = await toolbarCodec(context, id, gFFI);
  List<TToggleMenu> cursorToggles = await toolbarCursor(context, id, gFFI);
  List<TToggleMenu> displayToggles =
      await toolbarDisplayToggle(context, id, gFFI);
  if (isMobile) {
    displayToggles.insert(
        0,
        TToggleMenu(
            child: Text(translate('Lock canvas')),
            value: gFFI.canvasModel.locked,
            onChanged: (value) => gFFI.canvasModel.setLocked(value == true)));
  }

  List<TToggleMenu> privacyModeList = [];
  if ((gFFI.ffiModel.pi.features.privacyMode && gFFI.ffiModel.keyboard) ||
      privacyModeState.isNotEmpty) {
    privacyModeList = toolbarPrivacyMode(privacyModeState, context, id, gFFI);
    if (privacyModeList.length == 1) {
      displayToggles.add(privacyModeList[0]);
    }
  }

  dialogManager.show((setState, close, context) {
    var viewStyle =
        (viewStyleRadios.isNotEmpty ? viewStyleRadios[0].groupValue : '').obs;
    var imageQuality =
        (imageQualityRadios.isNotEmpty ? imageQualityRadios[0].groupValue : '')
            .obs;
    var codec = (codecRadios.isNotEmpty ? codecRadios[0].groupValue : '').obs;
    final radios = [
      for (var e in viewStyleRadios)
        Obx(() => getRadio<String>(
            e.child,
            e.value,
            viewStyle.value,
            e.onChanged != null
                ? (v) {
                    e.onChanged?.call(v);
                    if (v != null) viewStyle.value = v;
                  }
                : null)),
      // Show custom scale controls when custom view style is selected
      Obx(() => viewStyle.value == kRemoteViewStyleCustom
          ? MobileCustomScaleControls(ffi: gFFI)
          : const SizedBox.shrink()),
      const Divider(color: MyTheme.border),
      for (var e in imageQualityRadios)
        Obx(() => getRadio<String>(
            e.child,
            e.value,
            imageQuality.value,
            e.onChanged != null
                ? (v) {
                    e.onChanged?.call(v);
                    if (v != null) imageQuality.value = v;
                  }
                : null)),
      const Divider(color: MyTheme.border),
      for (var e in codecRadios)
        Obx(() => getRadio<String>(
            e.child,
            e.value,
            codec.value,
            e.onChanged != null
                ? (v) {
                    e.onChanged?.call(v);
                    if (v != null) codec.value = v;
                  }
                : null)),
      if (codecRadios.isNotEmpty) const Divider(color: MyTheme.border),
    ];
    final rxCursorToggleValues = cursorToggles.map((e) => e.value.obs).toList();
    final cursorTogglesList = cursorToggles
        .asMap()
        .entries
        .map((e) => Obx(() => CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            visualDensity: VisualDensity.compact,
            value: rxCursorToggleValues[e.key].value,
            onChanged: e.value.onChanged != null
                ? (v) {
                    e.value.onChanged?.call(v);
                    if (v != null) rxCursorToggleValues[e.key].value = v;
                  }
                : null,
            title: e.value.child)))
        .toList();

    final rxToggleValues = displayToggles.map((e) => e.value.obs).toList();
    final displayTogglesList = displayToggles
        .asMap()
        .entries
        .map((e) => Obx(() => CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            visualDensity: VisualDensity.compact,
            value: rxToggleValues[e.key].value,
            onChanged: e.value.onChanged != null
                ? (v) {
                    e.value.onChanged?.call(v);
                    if (v != null) rxToggleValues[e.key].value = v;
                  }
                : null,
            title: e.value.child)))
        .toList();
    final toggles = [
      ...cursorTogglesList,
      if (cursorToggles.isNotEmpty) const Divider(color: MyTheme.border),
      ...displayTogglesList,
    ];

    Widget privacyModeWidget = Offstage();
    if (privacyModeList.length > 1) {
      privacyModeWidget = ListTile(
        contentPadding: EdgeInsets.zero,
        visualDensity: VisualDensity.compact,
        title: Text(translate('Privacy mode')),
        onTap: () => setPrivacyModeDialog(
            dialogManager, privacyModeList, privacyModeState),
      );
    }

    var popupDialogMenus = List<Widget>.empty(growable: true);
    final resolution = getResolutionMenu(gFFI, id);
    if (resolution != null) {
      popupDialogMenus.add(ListTile(
        contentPadding: EdgeInsets.zero,
        visualDensity: VisualDensity.compact,
        title: resolution.child,
        onTap: () {
          close();
          resolution.onPressed?.call();
        },
      ));
    }
    final virtualDisplayMenu = getVirtualDisplayMenu(gFFI, id);
    if (virtualDisplayMenu != null) {
      popupDialogMenus.add(ListTile(
        contentPadding: EdgeInsets.zero,
        visualDensity: VisualDensity.compact,
        title: virtualDisplayMenu.child,
        onTap: () {
          close();
          virtualDisplayMenu.onPressed?.call();
        },
      ));
    }
    if (popupDialogMenus.isNotEmpty) {
      popupDialogMenus.add(const Divider(color: MyTheme.border));
    }

    return CustomAlertDialog(
      content: Column(
          mainAxisSize: MainAxisSize.min,
          children: displays +
              radios +
              popupDialogMenus +
              toggles +
              [privacyModeWidget]),
    );
  }, clickMaskDismiss: true, backDismiss: true).then((value) {
    _disableAndroidSoftKeyboard();
  });
}

TTextMenu? getVirtualDisplayMenu(FFI ffi, String id) {
  if (!showVirtualDisplayMenu(ffi)) {
    return null;
  }
  return TTextMenu(
    child: Text(translate("Virtual display")),
    onPressed: () {
      ffi.dialogManager.show((setState, close, context) {
        final children = getVirtualDisplayMenuChildren(ffi, id, close);
        return CustomAlertDialog(
          title: Text(translate('Virtual display')),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: children,
          ),
        );
      }, clickMaskDismiss: true, backDismiss: true).then((value) {
        _disableAndroidSoftKeyboard();
      });
    },
  );
}

TTextMenu? getResolutionMenu(FFI ffi, String id) {
  final ffiModel = ffi.ffiModel;
  final pi = ffiModel.pi;
  final resolutions = pi.resolutions;
  final display = pi.tryGetDisplayIfNotAllDisplay(display: pi.currentDisplay);

  final visible =
      ffiModel.keyboard && (resolutions.length > 1) && display != null;
  if (!visible) return null;

  return TTextMenu(
    child: Text(translate("Resolution")),
    onPressed: () {
      ffi.dialogManager.show((setState, close, context) {
        final children = resolutions
            .map((e) => getRadio<String>(
                  Text('${e.width}x${e.height}'),
                  '${e.width}x${e.height}',
                  '${display.width}x${display.height}',
                  (value) {
                    close();
                    bind.sessionChangeResolution(
                      sessionId: ffi.sessionId,
                      display: pi.currentDisplay,
                      width: e.width,
                      height: e.height,
                    );
                  },
                ))
            .toList();
        return CustomAlertDialog(
          title: Text(translate('Resolution')),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: children,
          ),
        );
      }, clickMaskDismiss: true, backDismiss: true).then((value) {
        _disableAndroidSoftKeyboard();
      });
    },
  );
}

void sendPrompt(bool isMac, String key) {
  final old = isMac ? gFFI.inputModel.command : gFFI.inputModel.ctrl;
  if (isMac) {
    gFFI.inputModel.command = true;
  } else {
    gFFI.inputModel.ctrl = true;
  }
  gFFI.inputModel.inputKey(key);
  if (isMac) {
    gFFI.inputModel.command = old;
  } else {
    gFFI.inputModel.ctrl = old;
  }
}

class FABLocation extends FloatingActionButtonLocation {
  FloatingActionButtonLocation location;
  double offsetX;
  double offsetY;
  FABLocation(this.location, this.offsetX, this.offsetY);

  @override
  Offset getOffset(ScaffoldPrelayoutGeometry scaffoldGeometry) {
    final offset = location.getOffset(scaffoldGeometry);
    return Offset(offset.dx + offsetX, offset.dy + offsetY);
  }
}
