import SwiftUI
import SnapNoteCore

struct JournalHeading: View {
    @ObservedObject var model: JournalSession
    let compact: Bool
    @Environment(\.noteTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @EnvironmentObject private var drag: JournalDrag

    private var selected: Date { JournalDay.date(model.day) ?? Date() }
    private var reviewing: Bool { model.page == .review }
    private var title: String {
        if reviewing { return "任务回顾" }
        if model.day == model.today { return "今天" }
        if model.day == JournalDay.adding(-1, to: model.today) { return "昨天" }
        if model.day == JournalDay.adding(1, to: model.today) { return "明天" }
        return JournalDay.short(model.day)
    }

    var body: some View {
        let temporaryWeek = drag.item != nil && (reviewing || compact)
        VStack(spacing: compact ? 3 : 8) {
            HStack(spacing: 10) {
                if reviewing {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(title).font(titleFont)
                        Text("今天和之前的待办 · 按原日期分组")
                            .font(.system(size: 11.5)).foregroundStyle(theme.secondary)
                    }
                    Spacer(minLength: 0)
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(String(model.groups.reduce(0) { $0 + $1.entries.count }))
                            .font(.system(size: compact ? 24 : 31, weight: .semibold, design: .rounded))
                            .contentTransition(.numericText())
                        Text("待办").font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(theme.accent)
                    .monospacedDigit()
                } else {
                    Button { model.pickDate() } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 7) {
                                Text(title).font(titleFont).minimumScaleFactor(0.72)
                                Image(systemName: "chevron.down").font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(theme.muted)
                            }
                            let week = "星期" + JournalDay.weekday(selected)
                            Text(title.hasSuffix("日") ? week : JournalDay.short(model.day) + " · " + week)
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(theme.secondary)
                        }
                        .contentShape(Rectangle())
                    }
                    .help("打开日历，跳转日期")
                    Spacer(minLength: 0)
                    if compact {
                        JournalDayArrow(model: model, delta: -1)
                        JournalDayArrow(model: model, delta: 1)
                    } else if model.day != model.today {
                        Button("今天") { model.showToday() }
                            .font(.system(size: 12, weight: .medium))
                            .foregroundStyle(theme.accent)
                            .padding(.horizontal, 10).padding(.vertical, 5)
                            .background(theme.selection, in: Capsule())
                    }
                    progressButton
                }
            }
            .lineLimit(1)
            .frame(height: compact ? 49 : 62)
            .opacity(temporaryWeek ? 0 : 1)
            .overlay {
                if temporaryWeek { JournalWeekStrip(model: model, temporary: true) }
            }
            if !reviewing && !compact { JournalWeekStrip(model: model) }
            theme.line.frame(height: 0.6).padding(.top, compact ? 2 : 4)
        }
    }

    private var titleFont: Font {
        theme == .cream ? .custom("STSongti-SC-Bold", size: compact ? 22 : 28)
            : .system(size: compact ? 20 : 25, weight: .bold)
    }

    private var progressButton: some View {
        let stats = model.progress
        let size: CGFloat = compact ? 40 : 52
        let finished = stats.total > 0 && stats.done == stats.total
        return Button { model.show(.review) } label: {
            ZStack {
                Circle().stroke(theme.accent.opacity(0.15), lineWidth: 4)
                Circle().trim(from: 0, to: stats.fraction)
                    .stroke(AngularGradient(colors: [theme.accent, theme.journalGlow, theme.accent], center: .center),
                            style: StrokeStyle(lineWidth: 4, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .shadow(color: theme.accent.opacity(0.26), radius: 3)
                if stats.total == 0 {
                    Image(systemName: "checklist")
                        .font(.system(size: compact ? 15 : 19, weight: .medium))
                        .foregroundStyle(theme.journalGradient)
                } else if finished {
                    Image(systemName: "checkmark").font(.system(size: 18, weight: .bold))
                        .foregroundStyle(theme.accent)
                } else {
                    Text("\(stats.done)/\(stats.total)")
                        .font(.system(size: compact ? 11 : 13, weight: .semibold, design: .rounded))
                        .monospacedDigit().lineLimit(1).minimumScaleFactor(0.56)
                        .padding(.horizontal, 4)
                        .contentTransition(.numericText())
                }
            }
            .frame(width: size, height: size)
            .contentShape(Circle())
            .padding(3)
            .animation(reduceMotion ? nil : .spring(duration: 0.4, bounce: 0.18), value: stats)
        }
        .help(stats.total == 0 ? "回顾未完成的任务" : "已完成 \(stats.done)/\(stats.total) · 已迁移 \(stats.migrated) · 已放弃 \(stats.cancelled) · 点击回顾")
        .accessibilityLabel("任务回顾，已完成 \(stats.done) 项，共 \(stats.total) 项")
    }

}

struct JournalWeekStrip: View {
    @ObservedObject var model: JournalSession
    var temporary = false
    @EnvironmentObject private var drag: JournalDrag
    @Environment(\.noteTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var highlight

    var body: some View {
        let reference = model.page == .day ? model.day : model.today
        let weekday = JournalDay.calendar.component(.weekday, from: JournalDay.date(reference) ?? Date())
        let start = JournalDay.adding(-((weekday + 5) % 7), to: reference)
        HStack(spacing: 2) {
            if !temporary { JournalDayArrow(model: model, delta: -7) }
            ForEach(0..<7, id: \.self) { index in
                dayButton(JournalDay.adding(index, to: start), index: index)
            }
            if !temporary { JournalDayArrow(model: model, delta: 7) }
        }
        .animation(reduceMotion ? nil : .snappy(duration: 0.22), value: model.day)
        .task {
            if temporary {
                await Task.yield()
                if !Task.isCancelled { drag.refreshWeek() }
            }
        }
    }

    private func dayButton(_ key: String, index: Int) -> some View {
        let chosen = key == model.day && !temporary
        let today = key == model.today
        let available = drag.item != nil && key >= model.today && key != drag.item?.day
        let targeted = drag.target == .move(key)
        let selected = drag.item == nil ? chosen : targeted
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        return Button { model.show(.day, on: key) } label: {
            VStack(spacing: 2) {
                Text(["一","二","三","四","五","六","日"][index])
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(selected ? theme.onAccent : theme.muted)
                Text(String(Int(key.suffix(2)) ?? 0))
                    .font(.system(size: 14, weight: .semibold, design: .rounded))
                    .foregroundStyle(selected ? theme.onAccent : today ? theme.accent : theme.ink)
                Circle().fill(model.days.contains(key) ? (selected ? theme.onAccent : theme.accent) : Color.clear)
                    .frame(width: 3.5, height: 3.5)
            }
            .frame(maxWidth: .infinity).frame(height: temporary ? 45 : 49)
            .background {
                if selected {
                    shape.fill(LinearGradient(colors: [theme.accent, theme.accent.opacity(0.86)],
                                              startPoint: .topLeading, endPoint: .bottomTrailing))
                        .shadow(color: theme.accent.opacity(0.23), radius: 5, y: 2)
                        .matchedGeometryEffect(id: "day", in: highlight)
                } else if available || today {
                    shape.fill(theme.selection)
                        .overlay(shape.strokeBorder(theme.accent.opacity(available ? 0.44 : 0), lineWidth: 1))
                }
            }
            .contentShape(Rectangle())
            .opacity(drag.item == nil || available ? 1 : 0.45)
            .scaleEffect(targeted && !reduceMotion ? 1.05 : 1)
            .offset(y: targeted && !reduceMotion ? (temporary ? -1 : -3) : 0)
            .animation(reduceMotion ? nil : .snappy(duration: 0.16), value: targeted)
        }
        // Keep the actual hit area fixed while the highlighted date lifts towards the pointer.
        .background(JournalDropDay(day: key, drag: drag))
        .accessibilityLabel(key + (today ? " 今天" : ""))
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

private struct JournalDayArrow: View {
    @ObservedObject var model: JournalSession
    let delta: Int
    @Environment(\.noteTheme) private var theme

    var body: some View {
        let label = (delta < 0 ? "上一" : "下一") + (abs(delta) == 1 ? "天" : "周")
        return Button { model.show(.day, on: JournalDay.adding(delta, to: model.day)) } label: {
            Image(systemName: delta < 0 ? "chevron.left" : "chevron.right")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(theme.secondary)
                .frame(width: 22, height: 28)
        }
        .buttonStyle(SubtleChromeButtonStyle(shape: .rounded(6)))
        .accessibilityLabel(label).help(label)
    }
}
