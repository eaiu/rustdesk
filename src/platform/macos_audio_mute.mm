#import <AudioToolbox/AudioServices.h>
#import <CoreAudio/CoreAudio.h>
#import <dispatch/dispatch.h>

#include <atomic>
#include <cstdint>
#include <map>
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
    std::map<AudioDeviceID, DeviceAudioSnapshot> snapshots;
    std::vector<AudioObjectPropertyAddress> systemListeners;
    std::vector<TrackedListener> deviceListeners;
};

// Generation and active flag are read lock-free inside CoreAudio HAL listener
// callbacks so those callbacks never block or acquire locks.
std::atomic<uint64_t> g_muteGen{0};
std::atomic<bool> g_muteActive{false};

dispatch_queue_t audioMuteQueue() {
    static dispatch_queue_t queue =
        dispatch_queue_create("com.rustdesk.host_audio_mute", DISPATCH_QUEUE_SERIAL);
    return queue;
}

// Accessed exclusively on audioMuteQueue().
MuteEngineState& engineState() {
    static MuteEngineState state;
    return state;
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
    if (!AudioObjectHasProperty(deviceID, &addr)) {
        return true;
    }
    UInt32 alive = 0;
    UInt32 size = sizeof(alive);
    OSStatus err = AudioObjectGetPropertyData(deviceID, &addr, 0, nullptr, &size, &alive);
    return err == noErr && alive != 0;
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

void handleSystemChangeOnQueue(uint64_t gen);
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
    for (UInt32 i = 0; i < inNumberAddresses; ++i) {
        if (inAddresses[i].mSelector == kAudioHardwarePropertyDefaultOutputDevice ||
            inAddresses[i].mSelector == kAudioHardwarePropertyDevices) {
            relevant = true;
            break;
        }
    }
    if (!relevant) {
        return noErr;
    }
    const uint64_t gen = g_muteGen.load(std::memory_order_acquire);
    dispatch_async(audioMuteQueue(), ^{
        handleSystemChangeOnQueue(gen);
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

void ensureDeviceMutedOnQueue(const MuteEngineState& state, AudioDeviceID deviceID) {
    const auto it = state.snapshots.find(deviceID);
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

void restoreDeviceSnapshot(AudioDeviceID deviceID, const DeviceAudioSnapshot& snapshot) {
    if (deviceID == kAudioObjectUnknown || !isDeviceAlive(deviceID)) {
        return;
    }
    switch (snapshot.method) {
        case MuteMethod::MuteProperty:
            for (const auto& entry : snapshot.savedMutes) {
                writeOutputUInt32(deviceID, kAudioDevicePropertyMute, entry.first, entry.second);
            }
            break;
        case MuteMethod::VirtualVolume:
            for (const auto& entry : snapshot.savedVolumes) {
                writeOutputFloat32(deviceID, kVirtualMainVolumeSelector, entry.first, entry.second);
            }
            break;
        case MuteMethod::ChannelVolume:
            for (const auto& entry : snapshot.savedVolumes) {
                writeOutputFloat32(
                    deviceID, kAudioDevicePropertyVolumeScalar, entry.first, entry.second);
            }
            break;
        case MuteMethod::None:
            break;
    }
}

DeviceAudioSnapshot snapshotAndMuteDevice(AudioDeviceID deviceID) {
    DeviceAudioSnapshot snapshot;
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
        detachAllDeviceListeners(state);
        return;
    }

    auto existing = state.snapshots.find(deviceID);
    if (existing != state.snapshots.end()) {
        ensureDeviceMutedOnQueue(state, deviceID);
        attachDeviceListeners(state, deviceID, existing->second);
        return;
    }

    DeviceAudioSnapshot snapshot = snapshotAndMuteDevice(deviceID);
    if (snapshot.method != MuteMethod::None) {
        auto [it, _] = state.snapshots.emplace(deviceID, std::move(snapshot));
        attachDeviceListeners(state, deviceID, it->second);
    } else {
        detachAllDeviceListeners(state);
    }
}

void handleSystemChangeOnQueue(uint64_t gen) {
    MuteEngineState& state = engineState();
    if (!state.active || state.activeGen != gen) {
        return;
    }

    const AudioDeviceID newDevice = getDefaultOutputDevice();
    if (newDevice != state.currentDevice) {
        const AudioDeviceID oldDevice = state.currentDevice;
        detachAllDeviceListeners(state);
        if (oldDevice != kAudioObjectUnknown) {
            auto it = state.snapshots.find(oldDevice);
            if (it != state.snapshots.end()) {
                restoreDeviceSnapshot(oldDevice, it->second);
                state.snapshots.erase(it);
            }
        }
        activateDeviceOnQueue(state, newDevice);
        return;
    }

    if (newDevice != kAudioObjectUnknown) {
        if (state.snapshots.find(newDevice) == state.snapshots.end()) {
            activateDeviceOnQueue(state, newDevice);
        } else {
            ensureDeviceMutedOnQueue(state, newDevice);
        }
    }
}

void handleDevicePropertyChangeOnQueue(uint64_t gen, AudioDeviceID deviceID) {
    MuteEngineState& state = engineState();
    if (!state.active || state.activeGen != gen || deviceID != state.currentDevice) {
        return;
    }
    ensureDeviceMutedOnQueue(state, deviceID);
}

}  // namespace

extern "C" bool MacSetHostSpeakerMute(bool enabled) {
    __block bool result = true;
    dispatch_sync(audioMuteQueue(), ^{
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
                    handleSystemChangeOnQueue(state.activeGen);
                } else if (cur != kAudioObjectUnknown) {
                    ensureDeviceMutedOnQueue(state, cur);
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
                restoreDeviceSnapshot(entry.first, entry.second);
            }
            state.snapshots.clear();
            state.currentDevice = kAudioObjectUnknown;
            result = true;
        }
    });
    return result;
}

extern "C" bool MacIsHostSpeakerMuteActive() {
    return g_muteActive.load(std::memory_order_acquire);
}
