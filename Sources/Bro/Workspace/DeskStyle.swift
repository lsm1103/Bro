import AppKit
import SwiftUI

/// 与协作会话中的浅灰侧栏、白色工作面和深色模式保持一致。
enum DeskPalette {
    private static func adaptive(_ light: Int, _ dark: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let rgb = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(rgb >> 16 & 255) / 255,
                           green: CGFloat(rgb >> 8 & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        })
    }

    static let paper = adaptive(0xffffff, 0x1c1c1d)
    static let rail = adaptive(0xf7f7f8, 0x141414)
    static let ink = adaptive(0x222325, 0xf0f0f1)
    static let soft = adaptive(0x606164, 0xb7b7bb)
    static let dim = adaptive(0x717378, 0x9c9ca2)
    static let divider = adaptive(0xe9e9ec, 0x303032)
    static let border = adaptive(0xdadbde, 0x404043)
    static let hover = adaptive(0xeeeef0, 0x29292b)
    static let selected = adaptive(0xe7e7ea, 0x303033)
    static let bubble = adaptive(0xf1f1f3, 0x2c2c2e)
    static let compose = adaptive(0xffffff, 0x232325)
    static let button = adaptive(0x232325, 0xf2f2f3)
    static let onButton = adaptive(0xffffff, 0x19191b)
    static let warm = adaptive(0x88591b, 0xe6bd80)
    static let success = adaptive(0x2d694d, 0x9bddb8)

    static let purple = (adaptive(0xece5fc, 0x46365d), adaptive(0x6345a7, 0xdac2ff))
    static let blue = (adaptive(0xdbe8fd, 0x293e60), adaptive(0x205cab, 0xb2d4fd))
    static let amber = (adaptive(0xf8e6d0, 0x543e27), adaptive(0x8a5028, 0xffce94))
    static let mint = (adaptive(0xd9eee4, 0x2e493d), adaptive(0x266247, 0xaddbc4))
}

struct DeskButtonStyle: ButtonStyle {
    var selected = false
    var radius: CGFloat = 8
    @State private var hovering = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .background {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(selected || configuration.isPressed
                        ? DeskPalette.selected
                        : hovering && isEnabled ? DeskPalette.hover : Color.clear)
            }
            .onHover { hovering = $0 }
            .opacity(isEnabled ? 1 : 0.45)
    }
}

struct DeskIconButton: View {
    let name: String
    let hint: String
    var size: CGFloat = 15
    var side: CGFloat = 29
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.system(size: size, weight: .regular))
                .frame(width: side, height: side)
                .foregroundStyle(DeskPalette.soft)
        }
        .buttonStyle(DeskButtonStyle())
        .accessibilityLabel(hint)
        .help(hint)
    }
}

struct DeskAvatar: View {
    let agent: AgentProfile?
    var size: CGFloat = 24

    private var colors: (Color, Color) {
        guard let person = agent else { return (DeskPalette.selected, DeskPalette.soft) }
        if person.isMine { return (DeskPalette.button, DeskPalette.onButton) }
        if person.role.contains("产品") { return DeskPalette.purple }
        if person.role.contains("测试") { return DeskPalette.amber }
        if person.role.contains("设计") { return DeskPalette.mint }
        if person.role.contains("研发") { return DeskPalette.blue }
        let index = person.name.utf8.reduce(0) { ($0 + Int($1)) % 4 }
        return [DeskPalette.purple, DeskPalette.blue, DeskPalette.amber, DeskPalette.mint][index]
    }

    var body: some View {
        Group {
            if agent?.isMine == true {
                Image(systemName: "terminal")
                    .font(.system(size: size * 0.51, weight: .semibold))
            } else {
                Text(String(agent?.name.prefix(1) ?? "?"))
                    .font(.system(size: size * 0.48, weight: .medium))
            }
        }
        .foregroundStyle(colors.1)
        .frame(width: size, height: size)
        .background(colors.0, in: Circle())
        .accessibilityHidden(true)
    }
}

struct DeskFaces: View {
    let people: [AgentProfile]
    var size: CGFloat = 23
    var outline = DeskPalette.paper

    var body: some View {
        HStack(spacing: -5) {
            ForEach(people.prefix(4)) { agent in
                DeskAvatar(agent: agent, size: size)
                    .overlay(Circle().stroke(outline, lineWidth: 1.5))
            }
        }
        .accessibilityHidden(true)
    }
}
