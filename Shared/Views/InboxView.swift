import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Where the inbox is shown. The Mac has a window and a menu bar extra; iPad
/// only uses `.window`.
enum InboxPresentation {
    case window
    case menuBar
}

/// The inbox screen shared by the Mac and iPad apps: the loading, signed-out
/// and restriction states, the error banners, the three-section `Table` and its
/// toolbar. Platform wrappers own window sizing and zoom (Mac) or scene setup
/// (iPad). The Mac's keyboard handling, double-click and focus stay here behind
/// `#if os(macOS)` because they depend on the table's own selection and focus.
struct InboxView: View {
    /// How (if at all) to surface an access restriction in the UI.
    enum RestrictionDisplay: Equatable {
        /// Don't surface anything (no restriction, or a personal `.user`
        /// namespace where the org-SSO copy makes no sense).
        case none
        /// Replace the inbox with the full-screen restriction message (the
        /// restricted namespace returned an empty inbox).
        case fullScreen
        /// Show the partial-results banner above a non-empty list.
        case banner
    }

    /// Pure, testable decision for whether and how to surface an access
    /// restriction. The org-SSO copy only applies to `.org` namespaces; a
    /// `.user` namespace never shows it (an SSO "authorize" prompt is
    /// nonsensical for a personal account), regardless of any restriction.
    ///
    /// `nonisolated`: `InboxView` is a `@MainActor` SwiftUI `View`, but this
    /// helper touches no actor state, so it's callable from any context
    /// (including synchronous tests) without hopping to the main actor.
    nonisolated static func shouldShowRestriction(
        kind: Namespace.Kind?,
        restriction: AccessRestriction?,
        inboxEmpty: Bool
    ) -> RestrictionDisplay {
        guard kind == .org, restriction != nil else { return .none }
        return inboxEmpty ? .fullScreen : .banner
    }

    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL

    @State private var selection: InboxItemID?
    #if os(macOS)
    @FocusState private var isInboxFocused: Bool
    #endif

    var presentation: InboxPresentation = .window

    /// The Mac window's ideal content height, owned by the Mac wrapper so it
    /// can lock it after the first sync. Unused on iPad.
    var idealHeight: CGFloat = 320

    /// Called each time `hasCompletedFirstSync` turns true (and on appear if it
    /// already is), before focus moves to the table. The Mac wrapper sizes the
    /// window here.
    var onFirstSyncCompleted: () -> Void = {}

    var body: some View {
        Group {
            if showLoadingScreen {
                loadingContent
            } else if app.authState == .signedOut || app.namespaces.isEmpty {
                unavailableContent
            } else if restrictionDisplay == .fullScreen, let restriction = app.accessRestriction {
                restrictionContent(restriction)
            } else {
                inboxList
            }
        }
        .macWindowFrame(idealHeight: idealHeight)
        .toolbar { toolbarContent }
        .safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                if let err = app.lastError {
                    bannerText(err, color: .red)
                }
                // Partial results still render the list; warn above it. The
                // empty case is handled by `restrictionContent` instead.
                if restrictionDisplay == .banner, let restriction = app.accessRestriction {
                    bannerText(restriction.bannerText(owner: ownerName, wording: app.auth.wording), color: .orange)
                }
            }
        }
        .onChange(of: app.hasCompletedFirstSync, initial: true) { _, completed in
            guard completed else { return }
            onFirstSyncCompleted()
            #if os(macOS)
            // Hand the Table first-responder status so arrow keys engage
            // without a prior mouse click (issue #26). Deferred by a
            // run-loop tick so the Table has been mounted by the time we
            // set focus on it.
            DispatchQueue.main.async {
                isInboxFocused = true
            }
            #endif
        }
    }

    // MARK: - First-sync gating

    private var showLoadingScreen: Bool {
        // Before the first sync completes, show a blank loading screen instead
        // of empty section headers or the "sign-in required" empty state.
        app.authState != .signedOut && !app.hasCompletedFirstSync && app.lastError == nil
    }

    private var loadingContent: some View {
        ZStack {
            Self.windowBackground
                .ignoresSafeArea()
            VStack(spacing: 8) {
                ProgressView()
                    .controlSize(.regular)
                Text("Loading...")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private static var windowBackground: Color {
        #if os(macOS)
        Color(NSColor.windowBackgroundColor)
        #else
        Color(uiColor: .systemBackground)
        #endif
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            if !app.namespaces.isEmpty {
                Picker("Namespace", selection: namespacePickerBinding) {
                    ForEach(app.namespaces) { ns in
                        Label {
                            Text(ns.displayName)
                        } icon: {
                            Image(systemName: ns.kind == .user ? "person.crop.circle" : "building.2")
                        }
                        .tag(Optional(ns))
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
            }
        }

        ToolbarItemGroup(placement: .primaryAction) {
            if app.isLoading {
                ProgressView()
                    .controlSize(.small)
                    .padding(.leading, 6)
            }

            Button {
                Task { await app.refresh() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .disabled(app.isLoading)
            .help("Refresh")
        }
    }

    private var namespacePickerBinding: Binding<Namespace?> {
        Binding(
            get: { app.activeNamespace },
            set: { newValue in
                if let newValue {
                    app.selectNamespace(newValue)
                }
            }
        )
    }

    private var unavailableContent: some View {
        ContentUnavailableView {
            Label(app.auth.wording.signedOutTitle, systemImage: "person.crop.circle.badge.exclamationmark")
        } description: {
            Text(app.auth.wording.signedOutDetail)
        } actions: {
            Button {
                Task { await app.refresh() }
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            .disabled(app.isLoading)
        }
    }

    /// Shown in place of an empty list when the active namespace returned no
    /// results because the token can't access it (e.g. unauthorized SSO org).
    private func restrictionContent(_ restriction: AccessRestriction) -> some View {
        ContentUnavailableView {
            Label(restriction.title(owner: ownerName), systemImage: "lock.shield")
        } description: {
            Text(restriction.detail(owner: ownerName, wording: app.auth.wording))
        } actions: {
            if let url = restriction.authorizationURL {
                Button {
                    openURL(url)
                } label: {
                    Label("Authorize Access", systemImage: "checkmark.shield")
                }
            }
            Button {
                Task { await app.refresh() }
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            .disabled(app.isLoading)
        }
    }

    private func bannerText(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(color)
            .lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.bar)
    }

    private var ownerName: String {
        app.activeNamespace?.owner ?? "this account"
    }

    private var isInboxEmpty: Bool {
        authoredPRs.isEmpty && reviewSection.isEmpty && assignedIssues.isEmpty
    }

    private var restrictionDisplay: RestrictionDisplay {
        Self.shouldShowRestriction(
            kind: app.activeNamespace?.kind,
            restriction: app.accessRestriction,
            inboxEmpty: isInboxEmpty
        )
    }

    // MARK: - List

    private var inboxList: some View {
        Table(of: InboxItem.self, selection: $selection) {
            TableColumn("Status") { item in
                StatusPill(text: item.statusText, color: item.statusColor)
            }
            .width(min: 110, ideal: 130, max: 170)

            TableColumn("Title") { item in
                HStack(spacing: 6) {
                    Text(item.title)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if item.isDraftPR {
                        DraftBadge()
                    }
                }
                .help(item.title)
            }
            // No max: Title absorbs leftover horizontal space (e.g. when zoomed in).
            .width(min: 100, ideal: 280)

            TableColumn("Author") { item in
                Text(item.author)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(.secondary)
            }
            .width(min: 60, ideal: 80, max: 130)

            TableColumn("Repo") { item in
                Text(repoShortName(item.repository))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(.secondary)
            }
            .width(min: 80, ideal: 120, max: 200)

            TableColumn("Link") { item in
                HStack {
                    Spacer(minLength: 0)
                    Link("#\(item.number)", destination: item.url)
                        .linkPointerStyle()
                        .font(.callout)
                        .monospacedDigit()
                        .lineLimit(1)
                }
            }
            .width(min: 48, ideal: 56, max: 70)
        } rows: {
            Section {
                ForEach(authoredItems) { item in
                    TableRow(item)
                        .contextMenu { linkContextMenu(url: item.url) }
                }
            } header: {
                SectionHeader(title: "Your PRs", count: authoredPRs.count)
            }

            Section {
                ForEach(reviewItems) { item in
                    TableRow(item)
                        .contextMenu { linkContextMenu(url: item.url) }
                }
            } header: {
                SectionHeader(title: "Awaiting your review", count: reviewSection.count)
            }

            Section {
                ForEach(issueItems) { item in
                    TableRow(item)
                        .contextMenu { linkContextMenu(url: item.url) }
                }
            } header: {
                SectionHeader(title: "Assigned issues", count: assignedIssues.count)
            }
        }
        #if os(macOS)
        .focused($isInboxFocused)
        .background(ListDoubleClickHandler { openSelection() })
        .onKeyPress(.return) {
            openSelection()
            return .handled
        }
        .onKeyPress(.space) {
            openSelection()
            return .handled
        }
        .onKeyPress(.escape) {
            guard selection != nil else { return .ignored }
            selection = nil
            return .handled
        }
        .onKeyPress(.downArrow) {
            guard selection == nil, let first = orderedItemIDs.first else { return .ignored }
            selection = first
            return .handled
        }
        .onKeyPress(.upArrow) {
            guard selection == nil, let last = orderedItemIDs.last else { return .ignored }
            selection = last
            return .handled
        }
        #endif
    }

    private var orderedItemIDs: [InboxItemID] {
        authoredPRs.map { .pr($0.id) }
        + reviewSection.map { .pr($0.id) }
        + assignedIssues.map { .issue($0.id) }
    }

    // MARK: - Table input rows

    private var authoredItems: [InboxItem] {
        authoredPRs.map(InboxItem.authoredPR)
    }

    private var reviewItems: [InboxItem] {
        reviewSection.map(InboxItem.reviewPR)
    }

    private var issueItems: [InboxItem] {
        assignedIssues.map { InboxItem.issue($0, viewerLogin: viewerLogin) }
    }

    // MARK: - Derived data

    private var authoredPRs: [PullRequest] {
        InboxOrdering.groupedByRepository(app.snapshot?.authoredPRs ?? [], repository: \.repository)
    }

    private var reviewSection: [ReviewInboxPR] {
        InboxOrdering.groupedByRepository(app.reviewSection, repository: \.pullRequest.repository)
    }

    private var assignedIssues: [Issue] {
        InboxOrdering.groupedByRepository(app.snapshot?.assignedIssues ?? [], repository: \.repository)
    }

    private var viewerLogin: String? {
        app.activeNamespace?.accountLogin
    }

    // MARK: - Row context menu

    @ViewBuilder
    private func linkContextMenu(url: URL) -> some View {
        Button("Open in Browser") { openURL(url) }
        Button("Copy Link") {
            #if os(macOS)
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(url.absoluteString, forType: .string)
            #else
            UIPasteboard.general.url = url
            #endif
        }
        Divider()
        ShareLink(item: url)
    }

    // MARK: - Selection helpers

    private func openSelection() {
        guard let selection else { return }
        switch selection {
        case .pr(let id):
            let reviewPRs = reviewSection.map(\.pullRequest)
            if let pr = (authoredPRs + reviewPRs).first(where: { $0.id == id }) {
                openURL(pr.url)
            }
        case .issue(let id):
            if let issue = assignedIssues.first(where: { $0.id == id }) {
                openURL(issue.url)
            }
        }
    }
}

private extension View {
    /// The Mac window's size constraints. Applied before the banner insets so
    /// the window's size is the same as before the shared view existed. iPad
    /// windows are sized by the system.
    @ViewBuilder
    func macWindowFrame(idealHeight: CGFloat) -> some View {
        #if os(macOS)
        frame(
            minWidth: 620,
            idealWidth: 720,
            minHeight: 320,
            idealHeight: idealHeight
        )
        #else
        self
        #endif
    }

    @ViewBuilder
    func linkPointerStyle() -> some View {
        #if os(macOS)
        pointerStyle(.link)
        #else
        self
        #endif
    }
}
