import SwiftUI
import SnapNoteCore

/// A preview is advisory. Don't mutate the text binding while the IME owns its marked range.
struct JournalInputPreview: View {
    @ObservedObject var model: JournalSession
    let compact: Bool
    @Environment(\.noteTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let preview = model.smartPreview
        HStack(spacing: compact ? 6 : 9) {
            if let preview {
                HStack(spacing: compact ? 5 : 7) {
                    Image(systemName: "calendar")
                    Text(dateTitle(preview.day)).monospacedDigit()
                        .help(preview.day)
                    if let time = preview.time {
                        Text(time).monospacedDigit().foregroundStyle(theme.eventColor)
                    }
                }.fixedSize()
                if preview.important {
                    Image(systemName: "flag.fill").accessibilityLabel("重要")
                    if !compact && preview.time == nil { Text("重要").fixedSize() }
                }
                if let tag = preview.tags.first {
                    Text(tag + (preview.tags.count == 1 ? "" : " +\(preview.tags.count - 1)"))
                        .lineLimit(1).help(preview.tags.joined(separator: " "))
                }
                Spacer(minLength: 0)
                Button { model.useLiteralInput() } label: {
                    HStack(spacing: 3) {
                        if !compact { Image(systemName: "arrow.uturn.backward").imageScale(.small) }
                        Text("按原文")
                    }
                    .foregroundStyle(theme.secondary).fixedSize()
                    .frame(height: 23).contentShape(Rectangle())
                }
                .help("这次不识别日期和类型，按原文记到当前页")
            } else if model.usingLiteralInput {
                Image(systemName: "text.alignleft")
                Text("原文 · " + dateTitle(model.day))
                Spacer(minLength: 0)
                Button("重新识别") { model.useLiteralInput(false) }.frame(height: 23)
            }
        }
        .font(.system(size: compact ? 11.5 : 12, weight: .medium))
        .foregroundStyle(theme.accent)
        .lineLimit(1)
        .padding(.horizontal, compact ? 8 : 10).padding(.vertical, 2)
        .background(theme.selection, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .disabled(model.isWriting)
        .animation(reduced ? nil : .easeOut(duration: 0.16), value: preview?.day)
    }

    private func dateTitle(_ day: String) -> String {
        if day == model.today { return "今天" }
        if day == JournalDay.adding(1, to: model.today) { return "明天" }
        if day == JournalDay.adding(2, to: model.today) { return "后天" }
        guard let date = JournalDay.date(day) else { return day }
        return JournalDay.short(day) + (compact ? "" : " 周" + JournalDay.weekday(date))
    }
}

/// Appears only after a second forward move, without taking keyboard focus from the current draft.
struct JournalStepSuggestion: View {
    @ObservedObject var model: JournalSession
    let entry: JournalEntry
    let compact: Bool
    @Environment(\.noteTheme) private var theme

    var body: some View {
        HStack(spacing: compact ? 6 : 9) {
            if !compact {
                Image(systemName: "arrow.triangle.branch")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(theme.accent)
                    .frame(width: 30, height: 30).background(theme.selection, in: Circle())
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(compact ? "先做哪一步？" : "已顺延两次，先做哪一步？")
                    .font(.system(size: compact ? 12.5 : 13, weight: .semibold))
                Text(entry.text).font(.system(size: 11.5))
                    .foregroundStyle(theme.secondary).help(entry.text)
            }
            .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            Button("拆一步") { model.startStep(entry) }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(theme.onAccent)
                .padding(.horizontal, 11).frame(height: 28)
                .background(theme.accent, in: Capsule())
                .fixedSize()
            Button("跳过") { model.skipStep() }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(theme.secondary)
                .frame(width: 34, height: 28).fixedSize()
                .help("这条任务不再提示，仍可从菜单添加下一步")
        }
        .padding(.horizontal, compact ? 10 : 12)
        .padding(.vertical, compact ? 7 : 10)
        .background(theme.selection, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .disabled(model.isWriting)
    }
}

struct JournalStepEditor: View {
    @ObservedObject var model: JournalSession
    let entry: JournalEntry
    @Environment(\.noteTheme) private var theme
    @FocusState private var editing: Bool

    var body: some View {
        ZStack {
            theme.ink.opacity(theme == .graphite ? 0.08 : 0.17)
                .ignoresSafeArea().contentShape(Rectangle())
                .onTapGesture { editing = true }
            VStack(alignment: .leading, spacing: 13) {
                HStack(spacing: 7) {
                    Image(systemName: "arrow.triangle.branch")
                        .foregroundStyle(theme.accent)
                    Text(entry.step == nil ? "先做哪一步？" : "编辑下一步")
                }.font(.system(size: 17, weight: .semibold))
                Text(entry.text).font(.system(size: 13)).foregroundStyle(theme.secondary)
                    .lineLimit(2).help(entry.text)
                TextField("下一步", text: $model.stepText, prompt: Text("例如，整理上周的三组数据"))
                    .labelsHidden()
                    .textFieldStyle(.plain).font(.system(size: 14))
                    .padding(.horizontal, 9).frame(height: 40)
                    .background(theme.surfaceElevated, in: RoundedRectangle(cornerRadius: 10))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(
                        editing ? theme.accent.opacity(0.65) : theme.line, lineWidth: 1))
                    .focused($editing)
                    .onSubmit { model.saveStep() }
                    .disabled(model.isWriting)
                if let problem = model.problem {
                    Text(problem).foregroundStyle(theme.danger).font(.system(size: 12)).lineLimit(3).help(problem)
                } else {
                    Text("勾选这一步后，原任务仍会保留。")
                        .font(.system(size: 12)).foregroundStyle(theme.muted).lineLimit(2)
                }
                HStack(spacing: 14) {
                    Spacer()
                    Button("取消") { model.cancelStep() }
                        .foregroundStyle(theme.secondary).frame(height: 30)
                        .disabled(model.isWriting)
                    Button { model.saveStep() } label: {
                        HStack(spacing: 6) {
                            Text("保存")
                            Image(systemName: "return").font(.system(size: 10, weight: .semibold))
                        }
                        .foregroundStyle(theme.onAccent)
                        .frame(width: 76, height: 30)
                        .background(theme.accent, in: Capsule())
                    }.disabled(!model.canSaveStep)
                }.font(.system(size: 13, weight: .medium))
            }
            .padding(18)
            .frame(maxWidth: 364)
            .background(theme.paper, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(theme.line))
            .shadow(color: .black.opacity(0.14), radius: 20, y: 7)
            .padding(.horizontal, 12)
        }
        .onAppear { editing = true }
        .onChange(of: model.isWriting) { _, busy in if !busy { editing = true } }
    }
}

struct JournalStepRow: View {
    @ObservedObject var model: JournalSession
    let entry: JournalEntry
    let title: String
    @Environment(\.noteTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let editable = entry.kind == .task
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "arrow.turn.down.right")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(theme.muted).frame(height: 22)
            Button { model.toggleStep(entry) } label: {
                Image(systemName: entry.stepDone ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(theme.eventColor)
                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                    .frame(width: 22, height: 22).contentShape(Rectangle())
            }
            .accessibilityLabel(entry.stepDone ? "恢复下一步" : "只完成这一步")
            .help(entry.stepDone ? "恢复下一步" : "只完成这一步，保留原任务")
            Button { model.startStep(entry) } label: {
                Text(title).font(.system(size: 13))
                    .foregroundStyle(entry.stepDone ? theme.muted : theme.secondary)
                    .strikethrough(entry.stepDone)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(minHeight: 22, alignment: .leading).contentShape(Rectangle())
            }.help(editable ? "编辑下一步" : "下一步")
        }
        .disabled(!editable)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: entry.stepDone)
    }
}

struct JournalEntryText: View {
    let text: String
    let marked: Bool
    @Environment(\.noteTheme) private var theme

    var body: Text {
        guard !marked else { return Text(verbatim: text) }
        let important = RapidInput.isImportant(text)
        let body = important ? String(text.dropFirst().drop(while: \.isWhitespace)) : text
        var styled = AttributedString(body)
        for range in RapidInput.tagRanges(in: body) {
            if let span = Range(range, in: styled) {
                styled[span].foregroundColor = theme.eventColor
                styled[span].inlinePresentationIntent = .stronglyEmphasized
            }
        }
        let title = Text(styled)
        guard important else { return title }
        return Text(Image(systemName: "flag.fill")).font(.system(size: 12)).foregroundColor(theme.accent)
            + Text(" ") + title
    }
}
