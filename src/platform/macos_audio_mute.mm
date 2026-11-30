#import <AudioToolbox/AudioServices.h>
#import <CoreAudio/CoreAudio.h>
#import <CoreFoundation/CoreFoundation.h>
#import <dispatch/dispatch.h>

#include <atomic>
#include <cstdint>
#include <map>
#include <string>
#include <utility>
#include <vector>

namespace {

#if defined(__MAC_12_0) && __MAC_OS_X_VERSION_MAX_ALLOWED >= __MAC_12_0
constexpr AudioObjectPropertyElement kMainElement = kAudioObjectPropertyElementMain;
constexpr AudioObjectPropertySelector kVirtualMainVolumeSelector =
    kAudioHardwareServiceDeviceProperty_VirtualMainVolume;
#else
constexpr AudioObjectPropertyElement kMainElement = kAudioObjectPropertyElementMaster;
constexpr AudioObjectPropertySelector kVirtualMainVolumeSelector =
    kAudioHardwareServiceDeviceProperty_VirtualMasterVolume;
#endif

constexpr Float32 kVolumeZeroEpsilon = 0.0001f;

enum class MuteMethod {
    None,
    MuteProperty,
    VirtualVolume,
    ChannelVolume,
};

struct DeviceAudioSnapshot {
    MuteMethod method = MuteMethod::None;
    std::string deviceUid;
    AudioDeviceID lastDeviceID = kAudioObjectUnknown;
    std::vector<std::pair<AudioObjectPropertyElement, UInt32>> savedMutes;
    std::vector<std::pair<AudioObjectPropertyElement, Float32>> savedVolumes;
};

struct TrackedListener {
    AudioObjectID objectID;
    AudioObjectPropertyAddress address;
};

struct MuteEngineState {
    bool active = false;
    uint64_t activeGen = 0;
    AudioDeviceID currentDevice = kAudioObjectUnknown;
    std::string currentDeviceKey;
    std::map<std::string, DeviceAudioSnapshot> snapshots;
    std::vector<AudioObjectPropertyAddress> systemListeners;
    std::vector<TrackedListener> deviceListeners;
};

// Generation and active flag are read lock-free inside CoreAudio HAL listener
// callbacks so those callbacks never block or acquire locks.
std::atomic<uint64_t> g_muteGen{0};
std::atomic<bool> g_muteActive{false};

const void* const kAudioMuteQueueKey = &kAudioMuteQueueKey;

dispatch_queue_t audioMuteQueue() {
    static dispatch_queue_t queue = [] {
        dispatch_queue_t q =
            dispatch_queue_create("com.rustdesk.host_audio_mute", DISPATCH_QUEUE_SERIAL);
        dispatch_queue_set_specific(
            q, kAudioMuteQueueKey, const_cast<void*>(kAudioMuteQueueKey), nullptr);
        return q;
    }();
    return queue;
}

void runOnAudioMuteQueue(dispatch_block_t block) {
    if (dispatch_get_specific(kAudioMuteQueueKey) == kAudioMuteQueueKey) {
        block();
    } else {
        dispatch_sync(audioMuteQueue(), block);
    }
}

// Immortally allocated (matching audioMuteQueue()) so LIFO atexit shutdown hooks
// and in-flight GCD callbacks can never observe destroyed containers on exit.
MuteEngineState& engineState() {
    static MuteEngineState* state = new MuteEngineState();
    return *state;
}

bool isDeviceAlive(AudioDeviceID deviceID) {
    if (deviceID == kAudioObjectUnknown) {
        return false;
    }
    AudioObjectPropertyAddress addr = {
        kAudioDevicePropertyDeviceIsAlive,
        kAudioObjectPropertyScopeGlobal,
        kMainElement,
    };
    UInt32 alive = 0;
    UInt32 size = sizeof(alive);
    OSStatus err = AudioObjectGetPropertyData(deviceID, &addr, 0, nullptr, &size, &alive);
    if (err == noErr) {
        return alive != 0;
    }
    return err == kAudioHardwareUnknownPropertyError;
}

AudioDeviceID getDefaultOutputDevice() {
    AudioDeviceID deviceID = kAudioObjectUnknown;
    UInt32 size = sizeof(deviceID);
    AudioObjectPropertyAddress addr = {
        kAudioHardwarePropertyDefaultOutputDevice,
        kAudioObjectPropertyScopeGlobal,
        kMainElement,
    };
    OSStatus err = AudioObjectGetPropertyData(
        kAudioObjectSystemObject, &addr, 0, nullptr, &size, &deviceID);
    if (err != noErr) {
        return kAudioObjectUnknown;
    }
    return deviceID;
}

std::string getDeviceUID(AudioDeviceID deviceID) {
    if (deviceID == kAudioObjectUnknown) {
        return {};
    }
    AudioObjectPropertyAddress addr = {
        kAudioDevicePropertyDeviceUID,
        kAudioObjectPropertyScopeGlobal,
        kMainElement,
    };
    CFStringRef uidRef = nullptr;
    UInt32 size = sizeof(uidRef);
    OSStatus err = AudioObjectGetPropertyData(deviceID, &addr, 0, nullptr, &size, &uidRef);
    if (err != noErr || uidRef == nullptr) {
        return {};
    }
    std::string result;
    const char* fastPtr = CFStringGetCStringPtr(uidRef, kCFStringEncodingUTF8);
    if (fastPtr != nullptr) {
        result = fastPtr;
    } else {
        const CFIndex length = CFStringGetLength(uidRef);
        const CFIndex maxSize =
            CFStringGetMaximumSizeForEncoding(length, kCFStringEncodingUTF8) + 1;
        if (maxSize > 1) {
            std::vector<char> buf(static_cast<size_t>(maxSize), '\0');
            if (CFStringGetCString(uidRef, buf.data(), maxSize, kCFStringEncodingUTF8)) {
                result = buf.data();
            }
        }
    }
    CFRelease(uidRef);
    return result;
}

std::string makeDeviceKey(AudioDeviceID deviceID, std::string* outUid) {
    std::string uid = getDeviceUID(deviceID);
    if (!uid.empty()) {
        if (outUid != nullptr) {
            *outUid = uid;
        }
        return "uid:" + uid;
    }
    if (outUid != nullptr) {
        outUid->clear();
    }
    return "id:" + std::to_string(deviceID);
}

AudioDeviceID translateUIDToDevice(const std::string& uid) {
    if (uid.empty()) {
        return kAudioObjectUnknown;
    }
    CFStringRef cfUid =
        CFStringCreateWithCString(kCFAllocatorDefault, uid.c_str(), kCFStringEncodingUTF8);
    if (cfUid == nullptr) {
        return kAudioObjectUnknown;
    }
    AudioObjectPropertyAddress addr = {
        kAudioHardwarePropertyTranslateUIDToDevice,
        kAudioObjectPropertyScopeGlobal,
        kMainElement,
    };
    AudioDeviceID deviceID = kAudioObjectUnknown;
    UInt32 size = sizeof(deviceID);
    OSStatus err = AudioObjectGetPropertyData(
        kAudioObjectSystemObject, &addr, sizeof(cfUid), &cfUid, &size, &deviceID);
    CFRelease(cfUid);
    if (err != noErr) {
        return kAudioObjectUnknown;
    }
    return deviceID;
}

AudioDeviceID resolveDeviceForSnapshot(const DeviceAudioSnapshot& snapshot) {
    if (!snapshot.deviceUid.empty()) {
        const AudioDeviceID translated = translateUIDToDevice(snapshot.deviceUid);
        return (translated != kAudioObjectUnknown && isDeviceAlive(translated))
                   ? translated
                   : kAudioObjectUnknown;
    }
    return (snapshot.lastDeviceID != kAudioObjectUnknown && isDeviceAlive(snapshot.lastDeviceID))
               ? snapshot.lastDeviceID
               : kAudioObjectUnknown;
}

bool isOutputPropertySettable(
    AudioDeviceID deviceID,
    AudioObjectPropertySelector selector,
    AudioObjectPropertyElement element) {
    AudioObjectPropertyAddress addr = {
        selector,
        kAudioDevicePropertyScopeOutput,
        element,
    };
    if (!AudioObjectHasProperty(deviceID, &addr)) {
        return false;
    }
    Boolean settable = false;
    OSStatus err = AudioObjectIsPropertySettable(deviceID, &addr, &settable);
    return err == noErr && settable;
}

bool readOutputUInt32(
    AudioDeviceID deviceID,
    AudioObjectPropertySelector selector,
    AudioObjectPropertyElement element,
    UInt32* outValue) {
    AudioObjectPropertyAddress addr = {
        selector,
        kAudioDevicePropertyScopeOutput,
        element,
    };
    UInt32 size = sizeof(*outValue);
    return AudioObjectGetPropertyData(deviceID, &addr, 0, nullptr, &size, outValue) == noErr;
}

bool writeOutputUInt32(
    AudioDeviceID deviceID,
    AudioObjectPropertySelector selector,
    AudioObjectPropertyElement element,
    UInt32 value) {
    AudioObjectPropertyAddress addr = {
        selector,
        kAudioDevicePropertyScopeOutput,
        element,
    };
    return AudioObjectSetPropertyData(deviceID, &addr, 0, nullptr, sizeof(value), &value) == noErr;
}

bool readOutputFloat32(
    AudioDeviceID deviceID,
    AudioObjectPropertySelector selector,
    AudioObjectPropertyElement element,
    Float32* outValue) {
    AudioObjectPropertyAddress addr = {
        selector,
        kAudioDevicePropertyScopeOutput,
        element,
    };
    UInt32 size = sizeof(*outValue);
    return AudioObjectGetPropertyData(deviceID, &addr, 0, nullptr, &size, outValue) == noErr;
}

bool writeOutputFloat32(
    AudioDeviceID deviceID,
    AudioObjectPropertySelector selector,
    AudioObjectPropertyElement element,
    Float32 value) {
    AudioObjectPropertyAddress addr = {
        selector,
        kAudioDevicePropertyScopeOutput,
        element,
    };
    return AudioObjectSetPropertyData(deviceID, &addr, 0, nullptr, sizeof(value), &value) == noErr;
}

void handleSystemChangeOnQueue(uint64_t gen, bool serviceRestarted);
void handleDevicePropertyChangeOnQueue(uint64_t gen, AudioDeviceID deviceID);

OSStatus onSystemPropertyChanged(
    AudioObjectID /*inObjectID*/,
    UInt32 inNumberAddresses,
    const AudioObjectPropertyAddress* inAddresses,
    void* /*inClientData*/) {
    if (!g_muteActive.load(std::memory_order_acquire)) {
        return noErr;
    }
    bool relevant = false;
    bool serviceRestarted = false;
    for (UInt32 i = 0; i < inNumberAddresses; ++i) {
        const AudioObjectPropertySelector selector = inAddresses[i].mSelector;
        if (selector == kAudioHardwarePropertyServiceRestarted) {
            relevant = true;
            serviceRestarted = true;
        } else if (
            selector == kAudioHardwarePropertyDefaultOutputDevice ||
            selector == kAudioHardwarePropertyDevices) {
            relevant = true;
        }
    }
    if (!relevant) {
        return noErr;
    }
    const uint64_t gen = g_muteGen.load(std::memory_order_acquire);
    dispatch_async(audioMuteQueue(), ^{
        handleSystemChangeOnQueue(gen, serviceRestarted);
    });
    return noErr;
}

OSStatus onDevicePropertyChanged(
    AudioObjectID inObjectID,
    UInt32 /*inNumberAddresses*/,
    const AudioObjectPropertyAddress* /*inAddresses*/,
    void* /*inClientData*/) {
    if (!g_muteActive.load(std::memory_order_acquire)) {
        return noErr;
    }
    const uint64_t gen = g_muteGen.load(std::memory_order_acquire);
    const AudioDeviceID deviceID = static_cast<AudioDeviceID>(inObjectID);
    dispatch_async(audioMuteQueue(), ^{
        handleDevicePropertyChangeOnQueue(gen, deviceID);
    });
    return noErr;
}

void attachSystemListeners(MuteEngineState& state) {
    if (!state.systemListeners.empty()) {
        return;
    }
    const AudioObjectPropertyAddress addresses[] = {
        {
            kAudioHardwarePropertyDefaultOutputDevice,
            kAudioObjectPropertyScopeGlobal,
            kMainElement,
        },
        {
            kAudioHardwarePropertyDevices,
            kAudioObjectPropertyScopeGlobal,
            kMainElement,
        },
        {
            kAudioHardwarePropertyServiceRestarted,
            kAudioObjectPropertyScopeGlobal,
            kMainElement,
        },
    };
    for (const auto& addr : addresses) {
        if (AudioObjectAddPropertyListener(
                kAudioObjectSystemObject, &addr, onSystemPropertyChanged, nullptr) == noErr) {
            state.systemListeners.push_back(addr);
        }
    }
}

void detachSystemListeners(MuteEngineState& state) {
    for (const auto& addr : state.systemListeners) {
        AudioObjectRemovePropertyListener(
            kAudioObjectSystemObject, &addr, onSystemPropertyChanged, nullptr);
    }
    state.systemListeners.clear();
}

void detachAllDeviceListeners(MuteEngineState& state) {
    for (const auto& listener : state.deviceListeners) {
        AudioObjectRemovePropertyListener(
            listener.objectID, &listener.address, onDevicePropertyChanged, nullptr);
    }
    state.deviceListeners.clear();
}

void attachDeviceListeners(
    MuteEngineState& state,
    AudioDeviceID deviceID,
    const DeviceAudioSnapshot& snapshot) {
    detachAllDeviceListeners(state);
    if (deviceID == kAudioObjectUnknown || snapshot.method == MuteMethod::None) {
        return;
    }

    auto addListener = [&](AudioObjectPropertySelector selector,
                           AudioObjectPropertyElement element) {
        AudioObjectPropertyAddress addr = {
            selector,
            kAudioDevicePropertyScopeOutput,
            element,
        };
        if (AudioObjectAddPropertyListener(
                deviceID, &addr, onDevicePropertyChanged, nullptr) == noErr) {
            state.deviceListeners.push_back({deviceID, addr});
        }
    };

    switch (snapshot.method) {
        case MuteMethod::MuteProperty:
            for (const auto& entry : snapshot.savedMutes) {
                addListener(kAudioDevicePropertyMute, entry.first);
            }
            break;
        case MuteMethod::VirtualVolume:
            for (const auto& entry : snapshot.savedVolumes) {
                addListener(kVirtualMainVolumeSelector, entry.first);
            }
            break;
        case MuteMethod::ChannelVolume:
            for (const auto& entry : snapshot.savedVolumes) {
                addListener(kAudioDevicePropertyVolumeScalar, entry.first);
            }
            break;
        case MuteMethod::None:
            break;
    }
}

void ensureDeviceMutedOnQueue(
    const MuteEngineState& state,
    const std::string& deviceKey,
    AudioDeviceID deviceID) {
    const auto it = state.snapshots.find(deviceKey);
    if (it == state.snapshots.end() || !isDeviceAlive(deviceID)) {
        return;
    }
    const DeviceAudioSnapshot& snapshot = it->second;
    switch (snapshot.method) {
        case MuteMethod::MuteProperty:
            for (const auto& entry : snapshot.savedMutes) {
                UInt32 current = 1;
                if (readOutputUInt32(deviceID, kAudioDevicePropertyMute, entry.first, &current) &&
                    current == 0) {
                    writeOutputUInt32(deviceID, kAudioDevicePropertyMute, entry.first, 1);
                }
            }
            break;
        case MuteMethod::VirtualVolume:
            for (const auto& entry : snapshot.savedVolumes) {
                Float32 current = 0.0f;
                if (readOutputFloat32(deviceID, kVirtualMainVolumeSelector, entry.first, &current) &&
                    current > kVolumeZeroEpsilon) {
                    writeOutputFloat32(deviceID, kVirtualMainVolumeSelector, entry.first, 0.0f);
                }
            }
            break;
        case MuteMethod::ChannelVolume:
            for (const auto& entry : snapshot.savedVolumes) {
                Float32 current = 0.0f;
                if (readOutputFloat32(
                        deviceID, kAudioDevicePropertyVolumeScalar, entry.first, &current) &&
                    current > kVolumeZeroEpsilon) {
                    writeOutputFloat32(
                        deviceID, kAudioDevicePropertyVolumeScalar, entry.first, 0.0f);
                }
            }
            break;
        case MuteMethod::None:
            break;
    }
}

bool restoreDeviceSnapshot(AudioDeviceID deviceID, const DeviceAudioSnapshot& snapshot) {
    if (deviceID == kAudioObjectUnknown || !isDeviceAlive(deviceID)) {
        return false;
    }
    bool allOk = true;
    switch (snapshot.method) {
        case MuteMethod::MuteProperty:
            for (const auto& entry : snapshot.savedMutes) {
                if (!writeOutputUInt32(
                        deviceID, kAudioDevicePropertyMute, entry.first, entry.second)) {
                    allOk = false;
                }
            }
            break;
        case MuteMethod::VirtualVolume:
            for (const auto& entry : snapshot.savedVolumes) {
                if (!writeOutputFloat32(
                        deviceID, kVirtualMainVolumeSelector, entry.first, entry.second)) {
                    allOk = false;
                }
            }
            break;
        case MuteMethod::ChannelVolume:
            for (const auto& entry : snapshot.savedVolumes) {
                if (!writeOutputFloat32(
                        deviceID, kAudioDevicePropertyVolumeScalar, entry.first, entry.second)) {
                    allOk = false;
                }
            }
            break;
        case MuteMethod::None:
            return false;
    }
    return allOk;
}

DeviceAudioSnapshot snapshotAndMuteDevice(AudioDeviceID deviceID, const std::string& deviceUid) {
    DeviceAudioSnapshot snapshot;
    snapshot.deviceUid = deviceUid;
    snapshot.lastDeviceID = deviceID;
    if (deviceID == kAudioObjectUnknown || !isDeviceAlive(deviceID)) {
        return snapshot;
    }

    // 1. Primary path: kAudioDevicePropertyMute on main element (0).
    if (isOutputPropertySettable(deviceID, kAudioDevicePropertyMute, kMainElement)) {
        UInt32 origMute = 0;
        if (readOutputUInt32(deviceID, kAudioDevicePropertyMute, kMainElement, &origMute)) {
            if (origMute != 0 ||
                writeOutputUInt32(deviceID, kAudioDevicePropertyMute, kMainElement, 1)) {
                snapshot.method = MuteMethod::MuteProperty;
                snapshot.savedMutes.emplace_back(kMainElement, origMute);
                return snapshot;
            }
        }
    }

    // 2. Per-channel mute fallback: channels 1 and 2.
    const AudioObjectPropertyElement channels[] = {1, 2};
    for (AudioObjectPropertyElement ch : channels) {
        if (!isOutputPropertySettable(deviceID, kAudioDevicePropertyMute, ch)) {
            continue;
        }
        UInt32 origMute = 0;
        if (!readOutputUInt32(deviceID, kAudioDevicePropertyMute, ch, &origMute)) {
            continue;
        }
        if (origMute != 0 || writeOutputUInt32(deviceID, kAudioDevicePropertyMute, ch, 1)) {
            snapshot.savedMutes.emplace_back(ch, origMute);
        }
    }
    if (!snapshot.savedMutes.empty()) {
        snapshot.method = MuteMethod::MuteProperty;
        return snapshot;
    }

    // 3. Volume-0 fallback: virtual main volume (HDMI/Bluetooth/virtual devices).
    if (isOutputPropertySettable(deviceID, kVirtualMainVolumeSelector, kMainElement)) {
        Float32 origVol = 0.0f;
        if (readOutputFloat32(deviceID, kVirtualMainVolumeSelector, kMainElement, &origVol)) {
            if (origVol <= kVolumeZeroEpsilon ||
                writeOutputFloat32(deviceID, kVirtualMainVolumeSelector, kMainElement, 0.0f)) {
                snapshot.method = MuteMethod::VirtualVolume;
                snapshot.savedVolumes.emplace_back(kMainElement, origVol);
                return snapshot;
            }
        }
    }

    // 4. Volume-0 fallback: scalar volume on main element (0).
    if (isOutputPropertySettable(deviceID, kAudioDevicePropertyVolumeScalar, kMainElement)) {
        Float32 origVol = 0.0f;
        if (readOutputFloat32(
                deviceID, kAudioDevicePropertyVolumeScalar, kMainElement, &origVol)) {
            if (origVol <= kVolumeZeroEpsilon ||
                writeOutputFloat32(
                    deviceID, kAudioDevicePropertyVolumeScalar, kMainElement, 0.0f)) {
                snapshot.method = MuteMethod::ChannelVolume;
                snapshot.savedVolumes.emplace_back(kMainElement, origVol);
                return snapshot;
            }
        }
    }

    // 5. Volume-0 fallback: scalar volume on channels 1 and 2.
    for (AudioObjectPropertyElement ch : channels) {
        if (!isOutputPropertySettable(deviceID, kAudioDevicePropertyVolumeScalar, ch)) {
            continue;
        }
        Float32 origVol = 0.0f;
        if (!readOutputFloat32(deviceID, kAudioDevicePropertyVolumeScalar, ch, &origVol)) {
            continue;
        }
        if (origVol <= kVolumeZeroEpsilon ||
            writeOutputFloat32(deviceID, kAudioDevicePropertyVolumeScalar, ch, 0.0f)) {
            snapshot.savedVolumes.emplace_back(ch, origVol);
        }
    }
    if (!snapshot.savedVolumes.empty()) {
        snapshot.method = MuteMethod::ChannelVolume;
    }
    return snapshot;
}

void activateDeviceOnQueue(MuteEngineState& state, AudioDeviceID deviceID) {
    state.currentDevice = deviceID;
    if (deviceID == kAudioObjectUnknown) {
        state.currentDeviceKey.clear();
        detachAllDeviceListeners(state);
        return;
    }

    std::string uid;
    const std::string key = makeDeviceKey(deviceID, &uid);
    state.currentDeviceKey = key;

    auto existing = state.snapshots.find(key);
    if (existing != state.snapshots.end()) {
        existing->second.lastDeviceID = deviceID;
        ensureDeviceMutedOnQueue(state, key, deviceID);
        attachDeviceListeners(state, deviceID, existing->second);
        return;
    }

    DeviceAudioSnapshot snapshot = snapshotAndMuteDevice(deviceID, uid);
    if (snapshot.method != MuteMethod::None) {
        auto [it, _] = state.snapshots.emplace(key, std::move(snapshot));
        attachDeviceListeners(state, deviceID, it->second);
    } else {
        detachAllDeviceListeners(state);
    }
}

void handleSystemChangeOnQueue(uint64_t gen, bool serviceRestarted) {
    MuteEngineState& state = engineState();
    if (!state.active || state.activeGen != gen) {
        return;
    }

    if (serviceRestarted) {
        detachAllDeviceListeners(state);
        detachSystemListeners(state);
        attachSystemListeners(state);
        state.currentDevice = kAudioObjectUnknown;
        state.currentDeviceKey.clear();
        activateDeviceOnQueue(state, getDefaultOutputDevice());
        return;
    }

    const AudioDeviceID newDevice = getDefaultOutputDevice();
    if (newDevice != state.currentDevice) {
        const std::string oldKey = state.currentDeviceKey;
        const std::string newKey =
            (newDevice != kAudioObjectUnknown) ? makeDeviceKey(newDevice, nullptr) : std::string();
        detachAllDeviceListeners(state);
        if (!oldKey.empty() && oldKey != newKey) {
            auto it = state.snapshots.find(oldKey);
            if (it != state.snapshots.end()) {
                const AudioDeviceID targetID = resolveDeviceForSnapshot(it->second);
                // Preserve the original snapshot if the device disappeared transiently
                // (e.g. coreaudiod restart or display/USB sleep) so reappearance restores cleanly.
                if (targetID != kAudioObjectUnknown && restoreDeviceSnapshot(targetID, it->second)) {
                    state.snapshots.erase(it);
                }
            }
        }
        activateDeviceOnQueue(state, newDevice);
        return;
    }

    if (newDevice != kAudioObjectUnknown) {
        if (state.currentDeviceKey.empty() ||
            state.snapshots.find(state.currentDeviceKey) == state.snapshots.end()) {
            activateDeviceOnQueue(state, newDevice);
        } else {
            ensureDeviceMutedOnQueue(state, state.currentDeviceKey, newDevice);
        }
    }
}

void handleDevicePropertyChangeOnQueue(uint64_t gen, AudioDeviceID deviceID) {
    MuteEngineState& state = engineState();
    if (!state.active || state.activeGen != gen || deviceID != state.currentDevice ||
        state.currentDeviceKey.empty()) {
        return;
    }
    ensureDeviceMutedOnQueue(state, state.currentDeviceKey, deviceID);
}

}  // namespace

extern "C" bool MacSetHostSpeakerMute(bool enabled) {
    __block bool result = true;
    runOnAudioMuteQueue(^{
        MuteEngineState& state = engineState();
        if (enabled) {
            if (!state.active) {
                const uint64_t newGen = g_muteGen.fetch_add(1, std::memory_order_acq_rel) + 1;
                state.active = true;
                state.activeGen = newGen;
                g_muteActive.store(true, std::memory_order_release);
                attachSystemListeners(state);
                activateDeviceOnQueue(state, getDefaultOutputDevice());
            } else {
                const AudioDeviceID cur = getDefaultOutputDevice();
                if (cur != state.currentDevice) {
                    handleSystemChangeOnQueue(state.activeGen, false);
                } else if (cur != kAudioObjectUnknown && !state.currentDeviceKey.empty()) {
                    ensureDeviceMutedOnQueue(state, state.currentDeviceKey, cur);
                }
            }
            result = state.active;
        } else {
            const uint64_t nextGen = g_muteGen.fetch_add(1, std::memory_order_acq_rel) + 1;
            g_muteActive.store(false, std::memory_order_release);
            state.active = false;
            state.activeGen = nextGen;

            // Remove listeners before writing restored values to prevent self-retrigger.
            detachAllDeviceListeners(state);
            detachSystemListeners(state);

            for (const auto& entry : state.snapshots) {
                const AudioDeviceID targetID = resolveDeviceForSnapshot(entry.second);
                if (targetID != kAudioObjectUnknown) {
                    restoreDeviceSnapshot(targetID, entry.second);
                }
            }
            state.snapshots.clear();
            state.currentDevice = kAudioObjectUnknown;
            state.currentDeviceKey.clear();
            result = true;
        }
    });
    return result;
}

extern "C" bool MacIsHostSpeakerMuteActive() {
    return g_muteActive.load(std::memory_order_acquire);
}
