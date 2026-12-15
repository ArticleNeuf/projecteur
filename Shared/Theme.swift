// Le kit partagé avec Platine (police, fond de page, composants), aux couleurs de l'icône de Projecteur.
@_exported import Coulisse
import SwiftUI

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
