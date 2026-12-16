import SwiftUI

/// Custom games section: manages and launches the games added by hand.
struct CustomGamesView: View {
    @Bindable var model: CustomGamesModel
    @State private var bar = StorefrontBarState()
    @State private var gridWidth: CGFloat = 0
    @State private var asking: GameAction?
    @State private var pickingInstall: GameAction?
    @State private var actionTitle = ""
    @Environment(AppModel.self) private var appModel: AppModel?
    @Environment(GamepadNavigator.self) private var gamepad: GamepadNavigator?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    private static var columns: [GridItem] {
        [GridItem(.adaptive(minimum: 160, maximum: 220), spacing: 16, alignment: .top)]
    }

    var body: some View {
        ZStack {
            if let selectedGame = model.selectedGame {
                CustomGameDetailView(model: model, game: selectedGame)
                    .transition(.asymmetric(insertion: .identity, removal: .opacity))
            } else {
                libraryContent
                    .transition(.asymmetric(insertion: .identity,
                                            removal: .opacity.combined(with: .scale(scale: reduceMotion ? 1 : 0.94))))
            }
        }
        .customGamePresentations(model)
    }

    @ViewBuilder
    private var libraryContent: some View {
        if model.games.isEmpty {
            emptyState
        } else {
            gamesGrid
        }
    }

    private var emptyState: some View {
        VStack(spacing: 20) {
            SymbolTile(name: "gamecontroller", colors: TileColors.violet, size: 56)
            VStack(spacing: 8) {
                Text(L10n.string("ui.custom.empty_title"))
                    .font(.system(size: 22, weight: .bold))
                Text(L10n.string("ui.custom.empty_description"))
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 440)
            }
            AccentCapsuleButton(
                title: L10n.string("ui.custom.add_game"),
                systemImage: "plus",
                size: .large,
                identifier: "custom-games-add-empty",
                action: { model.isAddingGame = true }
            )
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, ObeliskStyle.contentPadding)
        .onGamepadCommand(hints: .library(canAdd: true)) { command in
            switch command {
            case .confirm, .tertiary:
                model.isAddingGame = true
                return true
            default:
                return false
            }
        }
    }

    private var gamesGrid: some View {
        let games = model.sortedGames
        return ScrollViewReader { proxy in
            StorefrontScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Color.clear.frame(height: ObeliskStyle.titleBarHeight + 8)

                    if games.isEmpty {
                        VStack(spacing: 12) {
                            Image(systemName: "magnifyingglass")
                                .font(.system(size: 32, weight: .light))
                                .foregroundStyle(.secondary)
                            Text(L10n.string("ui.library.no_games_found"))
                                .font(.system(size: 18, weight: .semibold))
                            Button(L10n.string("ui.search.clear")) {
                                model.searchText = ""
                            }
                            .obeliskButtonStyle(.bordered)
                        }
                        .frame(maxWidth: .infinity, minHeight: 240)
                    } else {
                        LazyVGrid(columns: Self.columns, alignment: .leading, spacing: 18) {
                            ForEach(games) { game in
                                gameCard(game)
                                    .id(AnyHashable(game.id))
                            }
                        }
                        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { gridWidth = $0 }
                    }
                }
                .padding(.horizontal, ObeliskStyle.contentPadding)
                .padding(.bottom, 36)
            }
            .onScrollGeometryChange(for: Bool.self, of: { $0.contentOffset.y + $0.contentInsets.top > 10 }) { _, under in
                bar.showsBackdrop = under
            }
            .overlay(alignment: .top) {
                topBar
            }
            .ignoresSafeArea(.container, edges: .top)
            .forceQuitConfirmation(actionTitle, for: asking ?? .none, asking: $asking)
            .installDestinationPicker(actionTitle, picking: $pickingInstall, gamesFolder: appModel?.gamesFolder)
            .onGamepadCommand(hints: .library(canAdd: true)) { command in
                handleGamepad(command, games: games, proxy: proxy)
            }
        }
    }

    private func handleGamepad(_ command: GamepadCommand, games: [CustomGame], proxy: ScrollViewProxy) -> Bool {
        switch command {
        case .move(let direction):
            guard !games.isEmpty else { return false }
            let current = games.firstIndex { AnyHashable($0.id) == gamepad?.focusedID }
            let cols = GamepadGridMath.columns(containerWidth: gridWidth)
            guard let next = GamepadGridMath.nextIndex(current: current, count: games.count,
                                                       columns: cols, direction: direction) else {
                return false
            }
            let targetID = AnyHashable(games[next].id)
            gamepad?.focusedID = targetID
            withAnimation(.easeOut(duration: 0.16)) {
                proxy.scrollTo(targetID, anchor: .center)
            }
            return true
        case .confirm:
            guard !games.isEmpty else { return false }
            let target = games.first { AnyHashable($0.id) == gamepad?.focusedID } ?? games[0]
            gamepad?.focusedID = AnyHashable(target.id)
            withAnimation(ObeliskStyle.pageAnimation(reduceMotion: reduceMotion)) {
                model.selectedGame = target
            }
            return true
        case .secondary:
            guard !games.isEmpty else { return false }
            let target = games.first { AnyHashable($0.id) == gamepad?.focusedID } ?? games[0]
            gamepad?.focusedID = AnyHashable(target.id)
            let action = model.gameAction(for: target, place: .library)
            guard action.isAvailable else { return true }
            actionTitle = target.title
            action.run(asking: $asking, pickingInstall: $pickingInstall, gamesFolder: appModel?.gamesFolder)
            return true
        case .tertiary:
            model.isAddingGame = true
            return true
        case .cancel:
            if !model.searchText.isEmpty {
                model.searchText = ""
                return true
            }
            return false
        default:
            return false
        }
    }

    private var topBar: some View {
        LibraryGlassBar(
            searchText: $model.searchText,
            searchLabel: L10n.string("ui.search.placeholder"),
            showsBackdrop: bar.showsBackdrop
        ) {
            HStack(spacing: 10) {
                StorefrontGlassButton(
                    systemName: "plus",
                    size: 14,
                    label: L10n.string("ui.custom.add_game"),
                    identifier: "custom-games-add-bar",
                    action: { model.isAddingGame = true }
                )
                Text(L10n.string("model.section.custom.title"))
                    .font(.system(size: 14, weight: .semibold))
                Text(L10n.string("ui.library.game_count", Int64(model.games.count)))
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                sortMenu
            }
        }
    }

    private var sortMenu: some View {
        Menu {
            ForEach(CustomGameSortOption.allCases) { option in
                Button {
                    withAnimation(reduceMotion ? nil : ObeliskStyle.selectionAnimation) {
                        model.sortOption = option
                    }
                } label: {
                    HStack {
                        Text(option.title)
                        if model.sortOption == option {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.system(size: 11, weight: .semibold))
                Text(model.sortOption.title)
                    .font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 12)
            .frame(height: 36)
            .modifier(StorefrontControlGlass())
            .contentShape(.capsule)
        }
        .menuStyle(.button)
        .obeliskButtonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(L10n.string("ui.sort.library"))
        .help(L10n.string("ui.sort.library"))
    }

    private func gameCard(_ game: CustomGame) -> some View {
        LibraryCoverCard(
            title: game.title,
            accessibilityLabel: L10n.string("ui.library.game_accessibility", game.title,
                                            GameFormatting.lastPlayed(game.lastPlayed)),
            help: [game.title, game.formattedPlaytime].joined(separator: " · "),
            store: .custom,
            action: model.gameAction(for: game, place: .library),
            matchID: AnyHashable(game.id),
            open: {
                withAnimation(ObeliskStyle.pageAnimation(reduceMotion: reduceMotion)) {
                    model.selectedGame = game
                }
            }
        ) {
            CustomGameCoverView(game: game)
        }
        .contextMenu {
            let action = model.menuAction(for: game)
            Button(action: action.perform) {
                Label(action.title, systemImage: menuSymbol(action.kind))
            }
            .disabled(!action.isAvailable)
            Divider()
            Button {
                model.settingsGame = game
            } label: {
                Label(L10n.string("ui.custom.launch_settings_title"), systemImage: "slider.horizontal.3")
            }
            Button {
                model.editingGame = game
            } label: {
                Label(L10n.string("ui.custom.edit_game"), systemImage: "pencil")
            }
            Button {
                NSWorkspace.shared.selectFile(game.executablePath, inFileViewerRootedAtPath: "")
            } label: {
                Label(L10n.string("ui.custom.show_in_finder"), systemImage: "folder")
            }
            Divider()
            Button(role: .destructive) {
                model.gamePendingRemoval = game
            } label: {
                Label(L10n.string("ui.custom.remove_game"), systemImage: "trash")
            }
        }
    }

    private func menuSymbol(_ kind: GameAction.Kind) -> String {
        switch kind {
        case .launch: "play.fill"
        case .running: "stop.fill"
        default: "hourglass"
        }
    }
}

extension View {
    /// What a game added by hand's page and cards present, wherever its page
    /// shows: the Custom section or Home.
    func customGamePresentations(_ model: CustomGamesModel) -> some View {
        modifier(CustomGamePresentations(model: model))
    }
}

private struct CustomGamePresentations: ViewModifier {
    @Bindable var model: CustomGamesModel

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $model.isAddingGame) {
                AddCustomGameSheet(model: model, editingGame: nil)
            }
            .sheet(item: $model.editingGame) { game in
                AddCustomGameSheet(model: model, editingGame: game)
            }
            .sheet(item: $model.settingsGame) { game in
                CustomLaunchSettingsSheet(model: model, game: game)
            }
            .errorAlert(L10n.string("ui.custom.launch_failed"), message: $model.launchFailure)
            .confirmationDialog(
                model.gamePendingRemoval.map { L10n.string("ui.custom.remove_confirm_title", $0.title) } ?? "",
                isPresented: Binding(
                    get: { model.gamePendingRemoval != nil },
                    set: { if !$0 { model.gamePendingRemoval = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let game = model.gamePendingRemoval {
                    Button(L10n.string("ui.custom.remove_confirm_action"), role: .destructive) {
                        model.removeGame(game)
                        model.gamePendingRemoval = nil
                    }
                }
                Button(L10n.string("ui.common.cancel"), role: .cancel) {
                    model.gamePendingRemoval = nil
                }
            } message: {
                if let game = model.gamePendingRemoval {
                    Text(model.removalMessage(for: game))
                }
            }
    }
}
