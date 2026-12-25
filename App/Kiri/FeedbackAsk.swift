import AppKit
import KiriKit
import Observation
import SwiftUI

/// "What is missing in Kiri?", asked one time: a small notice over the
/// editor, in the place and the look of What's new (`FeedbackAskNotice`),
/// 20 seconds after a file opens on the third day of use. Answer… opens the
/// feedback window with the same question (`FeedbackWindow.Mode.missing`).
///
/// When to ask is `FeedbackAskPlan`'s. The question counts as asked as soon
/// as it shows, so neither a crash nor a quit can bring it back. At a moment
/// that doesn't suit (unsaved changes, a bar open), the next file that opens
/// tries again. It takes no keyboard, and the first edit closes it.
///
/// A test launch never reads or writes the preferences, and never asks but
/// for the question's own flags (`FeedbackAskSelfTest`).
@Observable final class FeedbackAsk {
    static let shared = FeedbackAsk()

    enum Action: String { case shown, answer, dismiss }

    /// The editor that shows the question. (Weak: a tab that closes takes it along.)
    @ObservationIgnored private weak var owner: EditorModel?
    /// Bumped when `owner` changes, which the views follow.
    private var ownerChanges = 0
    @ObservationIgnored private var pending: DispatchWorkItem?
    @ObservationIgnored private var plan = FeedbackAsk.saved
    /// (The self-test waits less.)
    @ObservationIgnored var pause = FeedbackAskPlan.pause

    /// "three days", for the notice.
    var daysInWords: String { plan.daysInWords }

    // MARK: What is kept

    private static var saved: FeedbackAskPlan {
        guard Telemetry.allowed else { return FeedbackAskPlan() }
        let d = UserDefaults.standard
        return FeedbackAskPlan(days: d.integer(forKey: Prefs.askDaysKey), lastDay: d.object(forKey: Prefs.askLastDayKey) as? Int,
                               isOver: d.bool(forKey: Prefs.askedKey))
    }

    private func change(_ change: (inout FeedbackAskPlan) -> Void) {
        let before = plan
        change(&plan)
        guard plan != before, Telemetry.allowed else { return }
        let d = UserDefaults.standard
        d.set(plan.days, forKey: Prefs.askDaysKey)
        d.set(plan.lastDay, forKey: Prefs.askLastDayKey)
        d.set(plan.isOver, forKey: Prefs.askedKey)
    }

    // MARK: When

    /// A file opened, of any kind, on this Mac or on a host.
    func fileOpened(at date: Date = Date()) {
        guard isOn, !plan.isOver else { return }
        change { $0.fileOpened(at: date, in: .current) }
        guard plan.isDue else { return }
        // Opening file after file: once that is over.
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.askIfItSuits() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + pause, execute: work)
    }

    private func askIfItSuits() {
        pending = nil
        guard plan.asks(at: moment), let model = FrontEditor.shared.editor else { return }
        change { $0.end() }
        setOwner(model)
        track(.shown)
    }

    /// What the front window is doing.
    private var moment: FeedbackAskPlan.Moment {
        var now = FeedbackAskPlan.Moment()
        now.sendsCrashReports = Telemetry.crashReportsOn
        now.sendsAnalytics = Telemetry.analyticsOn
        now.showedWhatsNew = WhatsNew.shared.showedThisLaunch
        now.askedAboutCrash = FeedbackWindow.askedAboutCrash
        let front = FrontEditor.shared
        guard let model = front.editor, let document = front.document, let window = front.tabs?.window, window.isVisible,
              !window.isMiniaturized, isFrontApp else {
            now.isInFront = false
            return now
        }
        now.hasUnsavedChanges = document.isDocumentEdited
        now.isWaitedFor = Waits.shared.isWaiting(on: document)
        now.isBusy = model.find.isOpen || model.palette.isOpen || model.goToLine.isOpen || model.annotate.isOpen
            || document.remote?.isReady == false || window.attachedSheet != nil || NSApp.modalWindow != nil || FeedbackWindow.isOpen
        return now
    }

    // MARK: The notice

    func shows(in model: EditorModel) -> Bool {
        _ = ownerChanges
        return owner === model
    }

    private func setOwner(_ model: EditorModel?) {
        owner = model
        ownerChanges += 1
    }

    /// `model`'s tab came forward in the window where `previous`'s, which
    /// shows the question, was: it goes along, but not to a document that
    /// Kiri wouldn't ask over.
    func follow(from previous: EditorModel, to model: EditorModel, document: KiriDocument) {
        guard owner === previous, previous !== model else { return }
        if document.isDocumentEdited || Waits.shared.isWaiting(on: document) { close() } else { setOwner(model) }
    }

    /// Something was typed, pasted or dropped into `model`'s document.
    func edited(_ model: EditorModel?) {
        if let model, shows(in: model) { close() }
    }

    /// Not now, Escape, or an edit.
    func close() {
        guard owner != nil else { return }
        setOwner(nil)
        track(.dismiss)
    }

    /// Answer…: the question goes, and then the window comes, whose
    /// screenshot of this one is thus without it.
    func answer() {
        guard owner != nil else { return }
        setOwner(nil)
        track(.answer)
        DispatchQueue.main.asyncAfter(deadline: .now() + Honey.quick + 0.06) { FeedbackWindow.show(.missing) }
    }

    /// Feedback was sent, asked for or not: Kiri needs no question any more.
    func feedbackSent() {
        change { $0.end() }
        pending?.cancel()
        pending = nil
        if owner != nil { setOwner(nil) }
    }

    private func track(_ action: Action) {
        Telemetry.track("feedback_ask", ["action": action.rawValue])
        #if DEBUG || KIRI_SELFTEST
        actionsForTests.append(action)
        #endif
    }

    // MARK: Test launches

    #if DEBUG || KIRI_SELFTEST
    /// What was counted, in order.
    @ObservationIgnored private(set) var actionsForTests: [Action] = []
    /// The question's own test: it asks in a launch that sends nothing, and
    /// in an app that is never in front.
    @ObservationIgnored var isTesting = false

    private var isOn: Bool { Telemetry.allowed || isTesting }
    private var isFrontApp: Bool { NSApp.isActive || isTesting }

    /// As it is with those values kept.
    func testStart(_ plan: FeedbackAskPlan) {
        isTesting = true
        self.plan = plan
        actionsForTests = []
        setOwner(nil)
    }

    var planForTests: FeedbackAskPlan { plan }
    #else
    private var isOn: Bool { Telemetry.allowed }
    private var isFrontApp: Bool { NSApp.isActive }
    #endif
}

// MARK: -

/// The question, in the look of What's new (`WhatsNewNotice`): quiet words
/// and two lines that are buttons, on a panel of its own over a document's
/// text.
struct FeedbackAskNotice: View {
    let days: String
    /// On the paper of an empty document (the hint's place), or over text.
    var onPaper: Bool
    var answer: () -> Void = { FeedbackAsk.shared.answer() }
    var close: () -> Void = { FeedbackAsk.shared.close() }

    var body: some View {
        // In a panel too low for all of it, without the words under the
        // question. (ViewThatFits takes the last one when none fits.)
        ViewThatFits(in: .vertical) {
            card(explains: true)
            card(explains: false)
        }
        .padding(.horizontal, 16)
        // Clear of line 1 and its number, and of the status capsule.
        .padding(.top, 40)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder private func card(explains: Bool) -> some View {
        let content = VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                Text(FeedbackWindow.question)
                    .font(.honey(.headline, weight: .heavy))
                    .foregroundStyle(Color.honeyFg)
                    .accessibilityAddTraits(.isHeader)
                if explains {
                    Text("You have used Kiri on \(days). One sentence helps.")
                        .font(.honey(.subheadline))
                        .foregroundStyle(Color.honeyMuted)
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            VStack(spacing: 2) {
                StartHintLine("Answer…", shortcut: nil, link: true, hovered: false, action: answer)
                // A key of the window, so that Escape reaches it from every
                // viewer and from the sidebar, without the keyboard's focus.
                StartHintLine("Not now", shortcut: KeyboardShortcut(.escape, modifiers: []), hovered: false, action: close)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, -8) // the lines' own inset, level with the text
        }
        .frame(maxWidth: 300)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("A question about Kiri")
        if onPaper {
            content.padding(.horizontal, 2)
        } else {
            content.padding(18).honeyPanel(radius: .card)
        }
    }
}
