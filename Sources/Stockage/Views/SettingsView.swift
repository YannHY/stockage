import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var updates = model.updates
        Form {
            Toggle(isOn: $updates.isAutomatic) {
                Text("Vérifier les mises à jour automatiquement")
                Text("Au lancement, une fois par jour au plus, Stockage demande à GitHub le numéro de la dernière version. GitHub voit votre adresse IP, mais Stockage n'envoie rien sur vos fichiers ni sur votre Mac.")
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
    }
}
