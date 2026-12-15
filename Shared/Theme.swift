// Le kit partagé avec Platine (police, fond de page, composants), aux couleurs de l'icône de Projecteur.
@_exported import Coulisse
import SwiftUI

extension Palette {
    /// La nuit indigo de l'icône et la lumière chaude de son faisceau.
    static let projecteur = Palette(base100: Color(hex: 0x0B0E27), base200: Color(hex: 0x120F33),
                                    base300: Color(hex: 0x1B1548), brand: Color(hex: 0xE3C7AE),
                                    brandContent: Color(hex: 0x0B0E27))
}

extension View {
    /// Le texte d'un bouton de verre en blanc, comme partout dans iOS : la couleur de marque y serait illisible.
    /// L'Apple TV garde le sien, qui s'inverse au focus.
    func glassLabel() -> some View {
        #if os(tvOS)
        self
        #else
        foregroundStyle(.white)
        #endif
    }
}
