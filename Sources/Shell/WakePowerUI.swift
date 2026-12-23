// MARK: - Scheduled Wake Power Copy, Minimalist Upgrade Card & Wide Split Onboarding Wizard (v1.5.0)

private enum WakePowerCopy {
    static func effectiveFloor(for state: StayLidState) -> Int {
        max(state.batteryThreshold, state.scheduledWakeMinBattery)
    }

    static func subtitle(for state: StayLidState) -> String {
        if state.isAcOnly {
            return L("Your battery limit is AC Only, so wake holds stay plugged-in only", "电量保护已设为「仅插电」，唤醒后仍仅在插电时保活")
        }
        if !state.allowScheduledWakeOnBattery {
            return L("On: keeps the Mac awake after a scheduled wake only while plugged in", "开启时：定时唤醒后仅在插电时保活")
        }
        let floor = effectiveFloor(for: state)
        let heatEN = state.scheduledWakeStopOnSeriousThermal ? "high heat" : "critical heat"
        let heatZH = state.scheduledWakeStopOnSeriousThermal ? "系统报告高温" : "系统报告严重过热"
        return L(
            "Off: also keeps the Mac awake on battery above \(floor)%. No fixed time limit; stops at \(floor)%, on \(heatEN), or when the task ends",
            "关闭时：电量高于 \(floor)% 时也可在电池供电下保活。不设固定时长；电量降到 \(floor)%、\(heatZH)或任务结束时停止"
        )
    }

    static func batteryCutoffSubtitle(for state: StayLidState) -> String {
        let floor = effectiveFloor(for: state)
        if state.batteryThreshold > state.scheduledWakeMinBattery {
            let t = state.batteryThreshold
            return L("Your Low-Battery Pause limit (\(t)%) is higher, so \(t)% applies", "你的低电量保护阈值（\(t)%）更高，以 \(t)% 为准")
        }
        return L("After a scheduled wake on battery, StayLid stops keeping the Mac awake when the charge drops to \(floor)%", "定时唤醒后使用电池供电时，电量降到 \(floor)% 即停止保活")
    }

    static func thermalCutoffSubtitle(for state: StayLidState) -> String {
        if state.scheduledWakeStopOnSeriousThermal {
            return L("Stops keeping the Mac awake on battery when macOS reports high or critical heat. Scheduled wakes always start only at normal or fair heat.", "电池供电时系统报告高温或严重过热即停止保活。无论哪种设置，定时唤醒启动时均要求系统处于正常或偏热状态。")
        }
        return L("Keeps running on battery while macOS reports high heat, and stops only at critical heat. Not recommended with the lid closed in a bag.", "电池供电时系统报告高温仍继续运行，仅在报告严重过热时停止。合盖放在包里时不建议使用。")
    }

    static func helpText(for state: StayLidState, passwordlessWakeOn: Bool) -> String {
        let floor = effectiveFloor(for: state)
        let heatEN = state.scheduledWakeStopOnSeriousThermal ? "high or critical heat" : "critical heat"
        let heatZH = state.scheduledWakeStopOnSeriousThermal ? "高温或严重过热" : "严重过热"
        let base = L(
            "On by default, so a scheduled wake does not keep your Mac awake on battery, for example closed in a bag. --hold sets how long StayLid waits for a task to take over; if none does, the Mac goes back to sleep when it ends. A task that took over runs until it finishes, its lease expires, or a stop condition is met. When off, a scheduled wake starts on battery only at normal or fair heat above \(floor)%, and stops within about 20 seconds when charge drops to \(floor)% or macOS reports \(heatEN) (on AC power, only critical heat stops it). StayLid cannot tell whether your Mac is in a bag, and macOS reports heat late: a Mac in a closed bag can get hot before this stops it.",
            "默认开启，定时唤醒不会在电池供电时让 Mac 保持运行（例如合盖放在包里时）。--hold 用于设置唤醒后等待任务接管的时长；若无任务接管，到期即恢复休眠；已接管的任务会一直运行到任务结束、租约到期或触发停止条件为止。关闭后，电池供电下仅在电量高于 \(floor)% 且系统报告正常或偏热时才启动保活，电量降到 \(floor)% 或系统报告\(heatZH)后约 20 秒内停止（插电时仅严重过热会停止）。StayLid 无法判断 Mac 是否在包里，且系统对温度的报告有滞后：合盖放在包里的 Mac 可能在停止前就已经变热。"
        )
        guard passwordlessWakeOn else { return base }
        return base + " " + L(
            "If you also turn off Only While Plugged In, any program under this account can schedule wakes that may keep the Mac awake on battery within these limits.",
            "如果同时关闭「仅插电时生效」，当前账户下任何程序预约的唤醒都可能在上述条件满足时让 Mac 在电池供电下保持运行。"
        )
    }
}

/// Visually indented child container nested directly under Scheduled Wake's "Only While Plugged In" toggle.
/// Keeps the custom battery and thermal fallback controls unmistakably attached to their parent switch.
private struct WakeBatteryLimitsWell: View {
    let state: StayLidState
    let onSelectBattery: (Int) -> Void
    let onSelectThermal: (Bool) -> Void

    var body: some View {
        let floor = WakePowerCopy.effectiveFloor(for: state)
        let stopOnHot = state.scheduledWakeStopOnSeriousThermal
        VStack(alignment: .leading, spacing: 9) {
            Text(L("BATTERY STOP LIMITS", "电池供电停止条件"))
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(Pal.tertiary)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    Image(systemName: "battery.25")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(Pal.battery.ink)
                        .accessibility(hidden: true)
                    Text(L("Stop on Battery At", "电量停止阈值"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(Pal.primary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text("\(floor)%")
                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                        .foregroundColor(Pal.battery.ink)
                        .padding(.horizontal, 6).frame(height: 17)
                        .background(Capsule().fill(Pal.battery.fill.opacity(0.15)))
                }
                Segmented(
                    items: StayLidState.scheduledWakeMinBatteryChoices.map { ($0, "\($0)%") },
                    selection: state.scheduledWakeMinBattery,
                    height: 23,
                    onSelect: onSelectBattery
                )
                .accessibilityElement(children: .contain)
                .accessibility(label: Text(L("Stop on Battery At", "电量停止阈值")))
                Text(WakePowerCopy.batteryCutoffSubtitle(for: state))
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundColor(Pal.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Rectangle().fill(Pal.hairline).frame(height: 0.5)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 5) {
                    Image(systemName: "thermometer")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(stopOnHot ? Pal.awake.ink : Pal.battery.ink)
                        .accessibility(hidden: true)
                    Text(L("Stop on Battery When", "温度停止阈值"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(Pal.primary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text(stopOnHot ? L("Hot", "高温即停") : L("Critical", "严重过热"))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundColor(stopOnHot ? Pal.awake.ink : Pal.battery.ink)
                        .padding(.horizontal, 6).frame(height: 17)
                        .background(Capsule().fill((stopOnHot ? Pal.awake.fill : Pal.battery.fill).opacity(0.15)))
                }
                Segmented(
                    items: [
                        (true, L("Hot (recommended)", "高温即停（推荐）")),
                        (false, L("Critical only", "严重过热才停"))
                    ],
                    selection: stopOnHot,
                    height: 23,
                    onSelect: onSelectThermal
                )
                .accessibilityElement(children: .contain)
                .accessibility(label: Text(L("Stop on Battery When", "温度停止阈值")))
                Text(WakePowerCopy.thermalCutoffSubtitle(for: state))
                    .font(.system(size: 10.5))
                    .foregroundColor(Pal.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Pal.control.opacity(0.50)))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Pal.hairline, lineWidth: 0.75))
        .padding(.leading, 33)
        .padding(.trailing, 10)
        .overlay(
            RoundedRectangle(cornerRadius: 1, style: .continuous)
                .fill(Pal.battery.fill.opacity(0.55))
                .frame(width: 2)
                .padding(.vertical, 3)
                .padding(.leading, 21),
            alignment: .leading
        )
        .padding(.top, 2)
        .padding(.bottom, 10)
    }
}

/// Minimalist, dismissible 1-step Wake Helper upgrade card shown in the 336pt menu bar panel for existing users
/// whose sleep rule is already installed but whose Wake Helper is missing or outdated. Never auto-prompts.
struct HelperUpgradeCard: View {
    @ObservedObject var store: AppStore
    @State private var passwordlessOverride: Bool?
    @State private var installedNow = false

    init(store: AppStore) {
        self.store = store
    }

    private var passwordlessWake: Bool {
        if let override = passwordlessOverride { return override }
        if case .pmsetPlusWake = store.ruleState { return true }
        return false
    }

    var body: some View {
        Card {
            if installedNow {
                HStack(alignment: .center, spacing: 10) {
                    ZStack {
                        Circle().fill(Pal.awake.fill).frame(width: 20, height: 20)
                        Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundColor(.white)
                    }.accessibility(hidden: true)
                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(L("Scheduled wake is on", "到点叫醒已开启"))
                            .font(.system(size: 13, weight: .semibold)).foregroundColor(Pal.primary)
                        Text(L("Keeps awake on AC by default · Change in Settings › Automation", "默认仅插电时唤醒后保活 · 在「设置 › 自动化」可改"))
                            .font(.system(size: 11.5)).foregroundColor(Pal.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 4)
                    Button(action: { store.dismissHelperUpgradeCard() }) {
                        Image(systemName: "xmark").font(.system(size: 9.5, weight: .semibold)).foregroundColor(Pal.tertiary)
                            .frame(width: 20, height: 20)
                    }.buttonStyle(Press(kind: .plain, radius: 10))
                        .help(L("Close", "关闭")).accessibility(label: Text(L("Close", "关闭")))
                }.padding(.horizontal, 12).padding(.vertical, 10)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    HStack(alignment: .top, spacing: 10) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Pal.awake.fill.opacity(0.14))
                            Image(systemName: "alarm").font(.system(size: 13, weight: .medium)).foregroundColor(Pal.awake.ink)
                        }.frame(width: 28, height: 28).accessibility(hidden: true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L("New: wake your Mac on schedule", "新：到点叫醒 Mac"))
                                .font(.system(size: 13, weight: .semibold)).foregroundColor(Pal.primary)
                            Text(L("Schedule wake or power-on. StayLid keeps your Mac awake afterward only while plugged in by default. Turning it on takes one authorization.", "可预约定时唤醒或开机；默认仅在插电时于唤醒后保持运行。开启时需授权一次。"))
                                .font(.system(size: 12)).foregroundColor(Pal.secondary).fixedSize(horizontal: false, vertical: true)
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        Button(action: { store.dismissHelperUpgradeCard() }) {
                            Image(systemName: "xmark").font(.system(size: 9.5, weight: .semibold)).foregroundColor(Pal.tertiary)
                                .frame(width: 20, height: 20)
                        }.buttonStyle(Press(kind: .plain, radius: 10)).disabled(store.privilegedOpInProgress)
                            .help(L("Not now", "以后再说")).accessibility(label: Text(L("Not now", "以后再说")))
                    }

                    Button(action: { passwordlessOverride = !passwordlessWake }) {
                        HStack(alignment: .top, spacing: 7) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 4, style: .continuous)
                                    .fill(passwordlessWake ? Pal.awake.fill : Color.clear)
                                    .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(passwordlessWake ? Color.clear : Pal.tertiary, lineWidth: 1))
                                    .frame(width: 14, height: 14)
                                if passwordlessWake {
                                    Image(systemName: "checkmark").font(.system(size: 8.5, weight: .bold)).foregroundColor(.white)
                                }
                            }.padding(.top, 1.5)
                            Text(L("Skip the password when booking wakes", "预约唤醒时免输密码"))
                                .font(.system(size: 12)).foregroundColor(Pal.secondary).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }.contentShape(Rectangle())
                    }
                    .buttonStyle(PlainButtonStyle())
                    .disabled(store.privilegedOpInProgress)
                    .padding(.leading, 38).padding(.top, 9)
                    .accessibility(label: Text(L("Skip the password when booking wakes", "预约唤醒时免输密码")))
                    .accessibility(value: Text(passwordlessWake ? L("On", "开") : L("Off", "关")))

                    if passwordlessWake {
                        Text(L("Any app under this account can schedule or cancel wake or power-on without a password (2m–30d, up to 8).", "当前账户下任何程序都能免密预约或取消唤醒、开机（2 分钟至 30 天，最多 8 条）。"))
                            .font(.system(size: 11.5)).foregroundColor(Pal.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 10).padding(.vertical, 7)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Pal.control))
                            .padding(.leading, 38).padding(.top, 6)
                    } else {
                        Text(L("Off: each scheduled wake asks for your admin password.", "未勾选：每次预约唤醒都要输入管理员密码。"))
                            .font(.system(size: 11.5)).foregroundColor(Pal.tertiary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.leading, 38).padding(.top, 4)
                    }

                    HStack(spacing: 8) {
                        Text(L("Change anytime in Settings", "随时可在设置里调整"))
                            .font(.system(size: 11.5)).foregroundColor(Pal.tertiary)
                        Spacer(minLength: 4)
                        Button(action: {
                            if store.installOrUpdateWakeHelper(passwordlessWake: passwordlessOverride) {
                                withAnimation(Motion.layoutAnim) { installedNow = true }
                            }
                        }) {
                            HStack(spacing: 5) {
                                Image(systemName: "lock.shield").font(.system(size: 11, weight: .medium))
                                Text(L("Turn On", "开启")).font(.system(size: 12.5, weight: .semibold))
                            }.padding(.horizontal, 13).frame(height: 26)
                        }.buttonStyle(Press(kind: .primary, radius: 7)).disabled(!store.canRunPrivilegedOp)
                    }.padding(.leading, 38).padding(.top, 10)
                }.padding(12)
            }
        }
    }
}

