import AppKit

/// SF Symbol icons for the file context menus, Finder-style: a small glyph left of each
/// command title. One source of truth so the list, icon, and gallery menus stay in sync,
/// and so hiding or reordering a command never leaves a stale icon behind.
enum MenuIcons {
    /// The SF Symbol name for a command id, or nil for commands shown without an icon.
    static func symbol(for commandID: String) -> String? {
        switch commandID {
        case "files.open": return "arrow.up.forward.app"
        case "files.showPackageContents": return "shippingbox"
        case "view.quickLook": return "eye"
        case "files.showOriginal": return "arrow.up.forward.square"
        case "files.makeAlias": return "arrowshape.turn.up.right"
        case "files.compress", "files.compress7z": return "doc.zipper"
        case "files.openInNewTab": return "plus.square.on.square"
        case "files.openInThisPane": return "rectangle.lefthalf.inset.filled"
        case "files.openInOtherPane": return "rectangle.righthalf.inset.filled"
        case "files.putBack": return "arrow.uturn.backward"
        case "files.deleteImmediately": return "trash.slash"
        case "files.emptyTrash": return "trash.fill"
        case "files.share": return "square.and.arrow.up"
        case "files.setDesktopPicture": return "photo"
        case "files.getInfo": return "info.circle"
        case "files.calculateSize": return "sum"
        case "files.download": return "arrow.down.circle"
        case "files.offload": return "icloud.slash"
        case "files.reveal": return "arrow.up.forward.square"
        case "files.revealInPathem": return "dot.viewfinder"
        case "files.pinToFolderTree", "files.unpinFromFolderTree": return "pin"
        case "view.revealInFolderTree": return "sidebar.squares.left"
        case "files.rename": return "pencil"
        case "files.trash": return "trash"
        case "files.newFolder": return "folder.badge.plus"
        case "files.newFolderWithSelection": return "plus.rectangle.on.folder"
        case "files.newFile": return "doc.badge.plus"
        case "files.copy": return "doc.on.doc"
        case "files.duplicate": return "plus.square.on.square"
        case "files.copyPath": return "link"
        case "files.copyName": return "textformat"
        case "files.cut": return "scissors"
        case "files.paste": return "doc.on.clipboard"
        case "files.extract": return "shippingbox"
        case "files.extractHere": return "arrow.down.doc"
        case "files.extractTo": return "folder"
        case "files.createTorrent": return "square.and.arrow.up.on.square"
        case "files.addToTorrents": return "arrow.down.circle"
        case "files.copyMagnetLink": return "link.badge.plus"
        case "files.ejectVolume": return "eject"
        case "view.options": return "slider.horizontal.3"
        case "files.combineCloudFolder": return "icloud.and.arrow.down"
        case "tools.runShortcut": return "square.2.layers.3d"
        default: return nil
        }
    }

    /// A menu-sized template image for an SF Symbol (nil if unavailable on this OS), tinted
    /// by the menu the way the system's own item images are.
    static func image(_ symbol: String) -> NSImage? {
        // 18pt to match the toolbar's default (.large) icon size, roughly Finder/Chrome: the old
        // 14pt read small and made menu rows tight to click.
        let config = NSImage.SymbolConfiguration(pointSize: 18, weight: .regular)
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
        image?.isTemplate = true
        return image
    }

    /// The menu image for a command id (nil if the command has no icon).
    static func image(forCommand commandID: String) -> NSImage? {
        guard let name = symbol(for: commandID) else { return nil }
        return image(name)
    }
}
