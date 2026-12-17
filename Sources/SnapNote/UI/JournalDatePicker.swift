import SwiftUI
import SnapNoteCore

/// A calendar inside the nonactivating panel. Browsing a month never moves a task.
struct JournalDatePicker: View {
    let initial: Date
    let excluding: String?
    let markedDays: Set<String>
    let schedulingNew: Bool
    let onSelect: (String) -> Void
    let onCancel: () -> Void

    @Environment(\.noteTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var visibleMonth: Date
    @State private var selection: Date
    @State private var choosingMonth = false

    private var calendar: Calendar { JournalDay.calendar }
    private var scheduling: Bool { schedulingNew || excluding != nil }
    private var animation: Animation? { reduceMotion ? nil : .easeOut(duration: 0.14) }

    init(initial: Date, excluding: String?, markedDays: Set<String>, schedulingNew: Bool = false,
         onSelect: @escaping (String) -> Void, onCancel: @escaping () -> Void) {
        self.initial = initial
        self.excluding = excluding
        self.markedDays = markedDays
        self.schedulingNew = schedulingNew
        self.onSelect = onSelect
        self.onCancel = onCancel

        let calendar = JournalDay.calendar
        var start = calendar.startOfDay(for: initial)
        if let excluding {
            start = max(start, calendar.startOfDay(for: Date()))
            if JournalDay.key(start) == excluding {
                start = calendar.date(byAdding: .day, value: 1, to: start) ?? start
            }
        }
        _selection = State(initialValue: start)
        _visibleMonth = State(initialValue: calendar.dateInterval(of: .month, for: start)?.start ?? start)
    }

    var body: some View {
        GeometryReader { proxy in
            let compact = proxy.size.height < 405 || proxy.size.width < 360
            let inset: CGFloat = compact ? 12 : 18
            // Keep six full weeks visible, including at the 320 × 340 panel minimum.
            let row = min(39, max(24, floor((proxy.size.height - 108 - 2 * inset - 20) / 6)))
            let surface = RoundedRectangle(cornerRadius: 17, style: .continuous)
            ZStack {
                (theme == .graphite ? theme.paper.opacity(0.72) : theme.ink.opacity(0.17))
                    .onTapGesture(perform: onCancel)
                    .accessibilityHidden(true)

                VStack(spacing: 0) {
                    header.frame(height: 32)
                    Group {
                        if choosingMonth {
                            months
                        } else {
                            days(row: row)
                        }
                    }
                    .frame(height: row * 6 + 24)
                    .padding(.vertical, 6)
                    theme.line.frame(height: 1)
                    footer.frame(height: 32).padding(.top, 7)
                }
                .lineLimit(1)
                .padding(inset)
                .frame(width: min(348, proxy.size.width - 20))
                .foregroundStyle(theme.ink)
                .buttonStyle(.plain)
                .background(theme.paper, in: surface)
                .overlay(surface.strokeBorder(theme.line, lineWidth: 0.8).allowsHitTesting(false))
                .shadow(color: theme.ink.opacity(theme == .graphite ? 0.04 : 0.14), radius: 15, y: 6)
                .animation(animation, value: choosingMonth)
                .animation(animation, value: selection)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var header: some View {
        let year = String(calendar.component(.year, from: visibleMonth))
        let month = calendar.component(.month, from: visibleMonth)
        return HStack(spacing: 4) {
            Button {
                choosingMonth.toggle()
            } label: {
                HStack(spacing: 6) {
                    Text(choosingMonth ? "\(year) 年" : "\(year) 年 \(month) 月")
                        .font(.system(size: 15, weight: .semibold))
                        .monospacedDigit()
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(theme.muted)
                        .rotationEffect(.degrees(choosingMonth ? 180 : 0))
                }
                .frame(height: 30)
                .contentShape(Rectangle())
            }
            .help(choosingMonth ? "返回日期" : "选择年份和月份")
            Spacer(minLength: 2)
            navigation(-1)
            Button {
                let today = Date()
                if scheduling {
                    showMonth(today)
                    if excluding != JournalDay.key(today) { selection = today }
                } else {
                    onSelect(JournalDay.key(today))
                }
            } label: {
                Text("今天")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(theme.accent)
                    .frame(width: 44, height: 25)
                    .background(theme.selection, in: Capsule())
            }
            .help("回到今天")
            navigation(1)
        }
    }

    private func navigation(_ direction: Int) -> some View {
        let unit: Calendar.Component = choosingMonth ? .year : .month
        let target = calendar.date(byAdding: unit, value: direction, to: visibleMonth)
        let allowed = target.map { canBrowse($0, unit: unit) } ?? false
        let title = choosingMonth ? (direction < 0 ? "上一年" : "下一年") : (direction < 0 ? "上个月" : "下个月")
        return Button {
            guard let target else { return }
            // Moving a year back to this year may land in an already elapsed month.
            if scheduling && !canBrowse(target, unit: .month) {
                visibleMonth = calendar.dateInterval(of: .month, for: Date())?.start ?? target
            } else {
                visibleMonth = target
            }
        } label: {
            Image(systemName: direction < 0 ? "chevron.left" : "chevron.right")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(theme.secondary)
                .frame(width: 27, height: 28)
                .contentShape(Rectangle())
        }
        .disabled(!allowed)
        .accessibilityLabel(title)
        .help(title)
    }

    private func canBrowse(_ date: Date, unit: Calendar.Component) -> Bool {
        guard calendar.component(.era, from: date) == 1,
              calendar.component(.year, from: date) <= 9999 else { return false }
        return !scheduling || calendar.compare(date, to: Date(), toGranularity: unit) != .orderedAscending
    }

    private func showMonth(_ date: Date) {
        visibleMonth = calendar.dateInterval(of: .month, for: date)?.start ?? date
        choosingMonth = false
    }

    private var months: some View {
        let selected = calendar.component(.month, from: selection)
        let sameYear = calendar.isDate(visibleMonth, equalTo: selection, toGranularity: .year)
        let first = calendar.dateInterval(of: .year, for: visibleMonth)?.start ?? visibleMonth
        return VStack(spacing: 4) {
            ForEach(0..<4, id: \.self) { row in
                HStack(spacing: 6) {
                    ForEach(1...3, id: \.self) { column in
                        let number = row * 3 + column
                        if let month = calendar.date(byAdding: .month, value: number - 1, to: first) {
                            let active = sameYear && number == selected
                            Button { showMonth(month) } label: {
                                Text("\(number) 月")
                                    .font(.system(size: 13, weight: active ? .semibold : .regular))
                                    .foregroundStyle(active ? theme.accent : theme.ink)
                                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    .background(active ? theme.selection : Color.clear, in: Capsule())
                                    .contentShape(Rectangle())
                            }
                            .disabled(!canBrowse(month, unit: .month))
                        }
                    }
                }
            }
        }
    }

    private func days(row: CGFloat) -> some View {
        let offset = (calendar.component(.weekday, from: visibleMonth) + 5) % 7
        let today = JournalDay.today
        let selected = JournalDay.key(selection)
        return VStack(spacing: 0) {
            HStack(spacing: 0) {
                ForEach(["一", "二", "三", "四", "五", "六", "日"], id: \.self) { name in
                    Text(name)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(theme.muted)
                        .frame(maxWidth: .infinity)
                        .accessibilityLabel("星期" + name)
                }
            }
            .frame(height: 24)
            ForEach(0..<6, id: \.self) { week in
                HStack(spacing: 0) {
                    ForEach(0..<7, id: \.self) { column in
                        let index = week * 7 + column - offset
                        if let date = calendar.date(byAdding: .day, value: index, to: visibleMonth) {
                            dayButton(date, today: today, selected: selected, row: row)
                        }
                    }
                }
                .frame(height: row)
            }
        }
    }

    private func dayButton(_ date: Date, today: String, selected: String, row: CGFloat) -> some View {
        let key = JournalDay.key(date)
        let active = key == selected
        let current = calendar.isDate(date, equalTo: visibleMonth, toGranularity: .month)
        let marked = markedDays.contains(key)
        let disabled = key.count != 10 || calendar.component(.era, from: date) != 1 ||
            (scheduling && (key < today || key == excluding))
        let ink = active ? theme.onAccent : (key == today ? theme.accent : theme.ink)
        let size = min(34, row - 2)
        return Button {
            if scheduling {
                guard key != excluding && key >= JournalDay.today else { return }
                selection = date
                if !current { showMonth(date) }
            } else {
                onSelect(key)
            }
        } label: {
            Text(String(calendar.component(.day, from: date)))
                .font(.system(size: row < 32 ? 12 : 13, weight: active || key == today ? .semibold : .regular))
                .monospacedDigit()
                .foregroundStyle(ink)
                .frame(width: size, height: size)
                .background {
                    if active {
                        Circle().fill(theme.accent)
                            .shadow(color: theme.accent.opacity(0.32), radius: 4, y: 1)
                    } else if key == today {
                        Circle().strokeBorder(theme.accent.opacity(0.65), lineWidth: 1)
                    }
                }
                .overlay(alignment: .bottom) {
                    if marked {
                        Circle().fill(active ? theme.onAccent : theme.accent)
                            .frame(width: 3, height: 3)
                            .padding(.bottom, row < 32 ? 2 : 3)
                    }
                }
                .opacity(disabled ? 0.42 : (current || active || key == today ? 1 : 0.48))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
        }
        .disabled(disabled)
        .accessibilityLabel(key + (key == today ? "，今天" : "") + (marked ? "，有记录" : ""))
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if !scheduling {
                Circle().fill(theme.accent).frame(width: 4, height: 4)
                Text("有记录").foregroundStyle(theme.muted)
            }
            Spacer(minLength: 0)
            Button(action: onCancel) {
                Text("取消")
                    .foregroundStyle(theme.secondary)
                    .frame(width: 46, height: 30)
                    .contentShape(Rectangle())
            }
            .keyboardShortcut(.cancelAction)
            if scheduling {
                let month = calendar.component(.month, from: selection)
                let day = calendar.component(.day, from: selection)
                let key = JournalDay.key(selection)
                let enabled = !choosingMonth && key.count == 10 && key != excluding && key >= JournalDay.today &&
                    calendar.isDate(selection, equalTo: visibleMonth, toGranularity: .month)
                Button {
                    guard enabled, key >= JournalDay.today else { return }
                    onSelect(key)
                } label: {
                    Text(enabled ? (schedulingNew ? "安排到 " : "移至 ") + "\(month) 月 \(day) 日" : "请选择日期")
                        .fontWeight(.medium)
                        .foregroundStyle(theme.onAccent)
                        .padding(.horizontal, 14)
                        .frame(height: 30)
                        .background(theme.accent, in: Capsule())
                }
                .disabled(!enabled)
            }
        }
        .font(.system(size: 12.5))
    }
}
