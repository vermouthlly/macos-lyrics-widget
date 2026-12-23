import SwiftUI

private enum HeadphoneBooleanSetting: Sendable {
    case noiseCancelling
    case ambientSound
    case focusOnVoice
    case touchSensor
    case speakToChat
    case pauseWhenTakenOff
}

struct HeadphoneDetailView: View {
    @ObservedObject var controller: XM4HeadphonesController

    var body: some View {
        ScrollView(.vertical, showsIndicators: false) {
            AdaptiveGlassContainer(spacing: 16) {
                VStack(alignment: .leading, spacing: 16) {
                    heroCard
                    soundSection
                    interactionSection
                    powerSection
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 38)
            .padding(.bottom, 22)
        }
        .frame(minWidth: 400, idealWidth: 440, minHeight: 540, idealHeight: 650)
        .background(fallbackBackground)
    }

    @ViewBuilder
    private var fallbackBackground: some View {
        if #available(macOS 26.0, *) {
            Color.clear
        } else {
            Rectangle().fill(.ultraThinMaterial)
        }
    }

    private var heroCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [
                                    (controller.isConnected ? Color.accentColor : Color.secondary).opacity(0.24),
                                    (controller.isConnected ? Color.accentColor : Color.secondary).opacity(0.08)
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        )
                        .overlay(
                            Circle()
                                .strokeBorder(Color.white.opacity(0.26), lineWidth: 0.75)
                        )
                    Image(systemName: "headphones")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(controller.isConnected ? Color.primary : Color.secondary)
                }
                .frame(width: 52, height: 52)

                VStack(alignment: .leading, spacing: 5) {
                    Text("WH-1000XM4")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(.primary)

                    HStack(spacing: 8) {
                        statusBadge
                        if let level = controller.batteryLevel {
                            batteryBadge(level: level)
                        } else if controller.isConnected {
                            Text("电量读取中…")
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Spacer(minLength: 8)

                Button(controller.isConnected ? "断开" : "连接") {
                    controller.toggleConnection()
                }
                .adaptiveGlassButton(prominent: !controller.isConnected)
                .disabled(isConnecting)
            }

            if case .failed(let reason) = controller.connectionState {
                Text(reason)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(16)
        .liquidGlassCard(cornerRadius: 20)
    }

    private var statusBadge: some View {
        let dotColor: Color = {
            switch controller.connectionState {
            case .connected: return .green
            case .connecting: return .orange
            case .disconnected, .failed: return .secondary
            }
        }()
        let label: String = {
            switch controller.connectionState {
            case .connected: return "已连接"
            case .connecting: return "连接中…"
            case .disconnected: return "未连接"
            case .failed: return "未连接"
            }
        }()

        return HStack(spacing: 5) {
            Circle()
                .fill(dotColor)
                .frame(width: 6.5, height: 6.5)
            Text(label)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(
            Capsule(style: .continuous)
                .fill(Color.primary.opacity(0.06))
        )
    }

    private func batteryBadge(level: Int) -> some View {
        let iconName: String = {
            switch level {
            case 80...100: return "battery.100"
            case 55..<80: return "battery.75"
            case 30..<55: return "battery.50"
            case 15..<30: return "battery.25"
            default: return "battery.0"
            }
        }()
        let tint: Color = level <= 20 ? .red : .green

        return HStack(spacing: 4) {
            Image(systemName: iconName)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(tint)
            Text("\(level)%")
                .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(.primary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(
            Capsule(style: .continuous)
                .fill(Color.primary.opacity(0.06))
        )
    }

    private var soundSection: some View {
        GlassSectionCard(title: "声音控制", systemImage: "waveform") {
            VStack(alignment: .leading, spacing: 12) {
                settingToggle(
                    "降噪",
                    value: controller.noiseCancelling,
                    setting: .noiseCancelling
                )

                Divider().opacity(0.35)

                settingToggle(
                    "环境声控制",
                    value: controller.ambientSoundEnabled,
                    setting: .ambientSound
                )

                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("环境声级别")
                            .font(.system(size: 13))
                        Spacer()
                        Text(ambientLevelTitle)
                            .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2.5)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(Color.primary.opacity(0.065))
                            )
                    }
                    Slider(
                        value: Binding(
                            get: { Double(controller.ambientLevel ?? 0) },
                            set: { controller.setAmbientLevel(Int($0.rounded())) }
                        ),
                        in: 0...20,
                        step: 1
                    )
                    .tint(LiquidGlassPalette.appleMusicAccent)
                }
                .disabled(!controller.isConnected || controller.ambientLevel == nil)
                .opacity((!controller.isConnected || controller.ambientLevel == nil) ? 0.55 : 1)

                Divider().opacity(0.35)

                settingToggle(
                    "聚焦人声",
                    value: controller.focusOnVoice,
                    extraEnabled: (controller.ambientLevel ?? 0) > 1,
                    setting: .focusOnVoice
                )
            }
        }
    }

    private var interactionSection: some View {
        GlassSectionCard(title: "详细设置", systemImage: "hand.tap") {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    settingToggle(
                        controller.touchSensorChangePending ? "触摸板控制（确认中…）" : "触摸板控制",
                        value: controller.touchSensorEnabled,
                        extraEnabled: !controller.touchSensorChangePending,
                        setting: .touchSensor
                    )
                    Text("控制手势音量，以及用手覆盖耳罩时切换到快速提醒模式。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                }

                Divider().opacity(0.35)

                settingToggle(
                    "Speak-to-Chat",
                    value: controller.speakToChatEnabled,
                    setting: .speakToChat
                )

                HStack {
                    Text("聆听时长")
                        .font(.system(size: 13))
                    Spacer()
                    Menu {
                        ForEach(XM4SpeakToChatTimeout.allCases, id: \.rawValue) { timeout in
                            Button {
                                controller.setSpeakToChatTimeout(timeout)
                            } label: {
                                if controller.speakToChatTimeout == timeout {
                                    Label(timeout.title, systemImage: "checkmark")
                                } else {
                                    Text(timeout.title)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(controller.speakToChatTimeout?.title ?? "读取中…")
                                .font(.system(size: 12, weight: .medium))
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 9.5, weight: .semibold))
                        }
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(Color.primary.opacity(0.07))
                                .overlay(
                                    Capsule(style: .continuous)
                                        .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.6)
                                )
                        )
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                }
                .disabled(!controller.isConnected || controller.speakToChatTimeout == nil)
                .opacity((!controller.isConnected || controller.speakToChatTimeout == nil) ? 0.55 : 1)

                Divider().opacity(0.35)

                settingToggle(
                    "摘下耳机时暂停",
                    value: controller.pauseWhenTakenOff,
                    setting: .pauseWhenTakenOff
                )
            }
        }
    }

    private var powerSection: some View {
        GlassSectionCard(title: "电源", systemImage: "bolt.fill") {
            VStack(alignment: .leading, spacing: 6) {
                Toggle(
                    isOn: Binding(
                        get: { controller.automaticPowerOffEnabled },
                        set: { controller.setAutomaticPowerOff($0) }
                    )
                ) {
                    Text("摘下耳机后自动关机")
                        .font(.system(size: 13))
                }
                .toggleStyle(.switch)

                Text("由耳机固件在摘下约 15 分钟后自动关机")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var isConnecting: Bool {
        if case .connecting = controller.connectionState {
            return true
        }
        return false
    }

    private var ambientLevelTitle: String {
        switch controller.ambientLevel {
        case 0: return "降噪"
        case 1: return "风噪降低"
        case let level?: return "级别 \(level)"
        case nil: return "--"
        }
    }

    private func settingToggle(
        _ title: String,
        value: Bool?,
        extraEnabled: Bool = true,
        setting: HeadphoneBooleanSetting
    ) -> some View {
        let enabled = controller.isConnected && value != nil && extraEnabled
        return Toggle(
            isOn: Binding(
                get: { value ?? false },
                set: { newValue in
                    switch setting {
                    case .noiseCancelling:
                        controller.setNoiseCancelling(newValue)
                    case .ambientSound:
                        controller.setAmbientSoundEnabled(newValue)
                    case .focusOnVoice:
                        controller.setFocusOnVoice(newValue)
                    case .touchSensor:
                        controller.setTouchSensor(newValue)
                    case .speakToChat:
                        controller.setSpeakToChat(newValue)
                    case .pauseWhenTakenOff:
                        controller.setPauseWhenTakenOff(newValue)
                    }
                }
            )
        ) {
            Text(title)
                .font(.system(size: 13))
        }
        .toggleStyle(.switch)
        .disabled(!enabled)
        .opacity(enabled ? 1 : 0.55)
    }
}

private struct GlassSectionCard<Content: View>: View {
    let title: String
    let systemImage: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: systemImage)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .padding(.leading, 6)

            content()
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .liquidGlassCard(cornerRadius: 18)
        }
    }
}
