import AuthenticationServices
import SwiftUI
import PassCore

/// VaultSpec Pass as an AutoFill provider: passwords, passkeys, one-time codes, and (from the AutoFill menu in any text
/// field) card, address and ID details such as Aadhaar and PAN.
///
/// Every request needs the vault, so every request shows UI: the extension unlocks with Face ID or Touch ID
/// (a password unlock would need more memory than iOS gives an AutoFill extension), then fills.
final class CredentialProviderViewController: ASCredentialProviderViewController {
    private lazy var model = AutoFillModel(context: extensionContext)

    override func viewDidLoad() {
        super.viewDidLoad()
        let host = UIHostingController(rootView: AutoFillRoot().font(.pass(.body)).environment(model).environment(model.store))
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        host.view.backgroundColor = .clear
        view.addSubview(host.view)
        host.didMove(toParent: self)
    }

    // MARK: Lists the user picks from

    override func prepareCredentialList(for serviceIdentifiers: [ASCredentialServiceIdentifier]) {
        model.request = .list(services: serviceIdentifiers, passkey: nil)
    }

    override func prepareCredentialList(for serviceIdentifiers: [ASCredentialServiceIdentifier],
                                        requestParameters: ASPasskeyCredentialRequestParameters) {
        model.request = .list(services: serviceIdentifiers, passkey: requestParameters)
    }

    override func prepareOneTimeCodeCredentialList(for serviceIdentifiers: [ASCredentialServiceIdentifier]) {
        model.request = .oneTimeCodes(services: serviceIdentifiers)
    }

    // MARK: A suggestion the user tapped

    override func provideCredentialWithoutUserInteraction(for credentialRequest: any ASCredentialRequest) {
        // The vault is never open in the background
        extensionContext.cancelRequest(withError: ASExtensionError(.userInteractionRequired))
    }

    override func prepareInterfaceToProvideCredential(for credentialRequest: any ASCredentialRequest) {
        model.request = .credential(credentialRequest)
    }

    // MARK: Saving a new passkey

    override func prepareInterface(forPasskeyRegistration registrationRequest: any ASCredentialRequest) {
        guard let request = registrationRequest as? ASPasskeyCredentialRequest else {
            extensionContext.cancelRequest(withError: ASExtensionError(.failed))
            return
        }
        model.request = .register(request)
    }

    // MARK: AutoFill ▸ VaultSpec Pass in any text field

    override func prepareInterfaceForUserChoosingTextToInsert() {
        model.request = .text
    }

    override func prepareInterfaceForExtensionConfiguration() {
        model.request = .configuration
    }
}
