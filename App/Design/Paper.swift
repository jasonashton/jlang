import SwiftUI
import UIKit

enum Paper {
    static let background = adaptive(light: 0xF7F4ED, dark: 0x191817)
    static let surface = adaptive(light: 0xEFEBE2, dark: 0x252320)
    static let ink = adaptive(light: 0x24211D, dark: 0xF0EBE3)
    static let secondary = adaptive(light: 0x625C53, dark: 0xBCB3A7)
    static let accent = adaptive(light: 0x80512D, dark: 0xE7B98B)
    static let accentInk = adaptive(light: 0xFFFFFF, dark: 0x231A12)
    static let rule = adaptive(light: 0xD7CFC1, dark: 0x514A42)
    static let unknownWord = adaptive(light: 0xEAD7B4, dark: 0x544032)

    private static func adaptive(light: UInt32, dark: UInt32) -> Color {
        Color(uiColor: UIColor { trait in
            let value = trait.userInterfaceStyle == .dark ? dark : light
            return UIColor(
                red: CGFloat((value >> 16) & 255) / 255,
                green: CGFloat((value >> 8) & 255) / 255,
                blue: CGFloat(value & 255) / 255,
                alpha: 1
            )
        })
    }
}

extension View {
    func paperForm() -> some View {
        scrollContentBackground(.hidden)
            .background(Paper.background)
            .foregroundStyle(Paper.ink)
            .tint(Paper.accent)
    }

    func paperCard(padding: CGFloat = 16) -> some View {
        self.padding(padding)
            .background(Paper.surface, in: RoundedRectangle(cornerRadius: 14))
    }
}
