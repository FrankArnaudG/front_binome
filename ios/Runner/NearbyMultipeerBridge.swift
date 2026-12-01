import Flutter
import MultipeerConnectivity

/// Pont natif iOS pour le canal `nearby_connections` / `nearby_connections/events` utilisé par le
/// package Dart `nearby_connections` (Android uniquement à l'origine — ce plugin ne fournit aucun
/// code natif iOS, voir pubspec.yaml). Ce fichier réimplémente CÔTÉ NATIF iOS le même contrat de
/// canal (mêmes noms de méthode, mêmes clés d'arguments, mêmes noms d'événements "ad.*"/"dis.*"/
/// "onPayloadReceived") avec MultipeerConnectivity (Bluetooth + Wifi, l'équivalent Apple de Nearby
/// Connections) — voir demande utilisateur : "comment faire pour avoir ce mode sur iphone" (mode
/// "présentiel connecté" des 7 jeux). AUCUN changement côté Dart n'est nécessaire : nearby_comms.dart
/// et les 7 *_nearby_connect_screen.dart continuent d'utiliser `package:nearby_connections` tel quel,
/// seul le code natif qui répond à ces canaux diffère par plateforme.
///
/// Limite assumée (voir demande utilisateur, confirmée avant de lancer ce chantier) : ne communique
/// PAS avec un Android en face — Nearby Connections et MultipeerConnectivity sont deux protocoles
/// propriétaires non interopérables. Un iPhone ne peut donc voir/se connecter qu'à un autre iPhone
/// exécutant cette même app.
class NearbyMultipeerBridge: NSObject, FlutterStreamHandler, MCSessionDelegate, MCNearbyServiceAdvertiserDelegate, MCNearbyServiceBrowserDelegate {

    static let methodChannelName = "nearby_connections"
    static let eventChannelName = "nearby_connections/events"

    private var eventSink: FlutterEventSink?

    private var myPeerID: MCPeerID?
    private var session: MCSession?
    private var advertiser: MCNearbyServiceAdvertiser?
    private var browser: MCNearbyServiceBrowser?

    /// `true` si CE device a appelé startAdvertising (émet les événements "ad.*"), `false` s'il a
    /// appelé startDiscovery/requestConnection (émet "dis.*") — reproduit la distinction du plugin
    /// Android, dont le code Dart (nearby_comms.dart, les 7 *_nearby_connect_screen.dart) dépend déjà.
    private var isAdvertiserRole = false

    /// endpointId opaque <-> MCPeerID réel — Nearby Connections (Android) génère des endpointId
    /// courts et stables ; MultipeerConnectivity n'a que des MCPeerID, on génère notre propre
    /// identifiant de découverte/connexion pour coller au même contrat que le plugin Android.
    private var peersByEndpointId: [String: MCPeerID] = [:]
    private var endpointIdsByPeer: [MCPeerID: String] = [:]

    /// Invitations reçues côté hôte (advertiser), en attente d'acceptConnection/rejectConnection
    /// depuis Dart — voir *_nearby_connect_screen.dart._onConnectionInitiated, qui décide après
    /// coup selon l'identité annoncée (NearbyIdentity), jamais immédiatement à la réception.
    private var pendingInvitations: [String: (Bool, MCSession?) -> Void] = [:]

    /// Endpoints pour lesquels onConnectionResult(CONNECTED) a déjà été émis — distingue, à la
    /// transition MCSessionState.notConnected, un simple échec de négociation (→ onConnectionResult)
    /// d'une vraie coupure après connexion établie (→ onDisconnected), comme le plugin Android.
    private var connectedEndpointIds: Set<String> = []

    private var nextPayloadId = 1

    /// Un type de service Bonjour doit faire ≤15 caractères et n'utiliser que des lettres
    /// minuscules/chiffres/tirets (RFC 6763) — incompatible avec les identifiants Android
    /// ("app.binome.memory_game", voir chaque *_nearby_connect_screen.dart `_kNearbyServiceId`).
    /// Table figée : ce sont les 7 seuls serviceId existants dans l'app.
    private static let serviceTypeByServiceId: [String: String] = [
        "app.binome.memory_game": "bno-memory",
        "app.binome.tic_tac_toe": "bno-tictactoe",
        "app.binome.dot_squares": "bno-dotsquares",
        "app.binome.number_hunt": "bno-numhunt",
        "app.binome.war_card": "bno-warcard",
        "app.binome.suit_battle": "bno-suitbattle",
        "app.binome.battleship": "bno-battleship",
    ]

    static func register(with registrar: FlutterPluginRegistrar) {
        let instance = NearbyMultipeerBridge()
        let methodChannel = FlutterMethodChannel(name: methodChannelName, binaryMessenger: registrar.messenger())
        let eventChannel = FlutterEventChannel(name: eventChannelName, binaryMessenger: registrar.messenger())
        methodChannel.setMethodCallHandler { call, result in
            instance.handle(call, result: result)
        }
        eventChannel.setStreamHandler(instance)
    }

    // MARK: - FlutterStreamHandler

    func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
        self.eventSink = events
        return nil
    }

    func onCancel(withArguments arguments: Any?) -> FlutterError? {
        self.eventSink = nil
        return nil
    }

    private func emit(_ payload: [String: Any]) {
        DispatchQueue.main.async { [weak self] in
            self?.eventSink?(payload)
        }
    }

    // MARK: - MethodChannel

    private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        switch call.method {
        case "startAdvertising":
            startAdvertising(call, result: result)
        case "stopAdvertising":
            stopAdvertising()
            result(nil)
        case "startDiscovery":
            startDiscovery(call, result: result)
        case "stopDiscovery":
            stopDiscovery()
            result(nil)
        case "stopAllEndpoints":
            stopAllEndpoints()
            result(nil)
        case "disconnectFromEndpoint":
            // Jamais appelé par l'app (connexions point à point 1-à-1 uniquement, voir les 7
            // *_nearby_connect_screen.dart) — MCSession ne permet de toute façon pas de déconnecter
            // UN SEUL pair sans couper toute la session.
            stopAllEndpoints()
            result(nil)
        case "requestConnection":
            requestConnection(call, result: result)
        case "acceptConnection":
            acceptConnection(call, result: result)
        case "rejectConnection":
            rejectConnection(call, result: result)
        case "sendBytesPayload":
            sendBytesPayload(call, result: result)
        case "sendFilePayload", "cancelPayload", "copyFileAndDeleteOriginal":
            // Jamais utilisés par cette app (voir nearby_comms.dart et les transports de jeu — texte/
            // voix/vidéo/état de jeu passent tous par sendBytesPayload).
            result(FlutterError(code: "UNSUPPORTED", message: "Not implemented on iOS", details: nil))
        default:
            result(FlutterMethodNotImplemented)
        }
    }

    private func resetSession(nickname: String) -> MCSession {
        session?.disconnect()
        let peerID = MCPeerID(displayName: nickname)
        let newSession = MCSession(peer: peerID, securityIdentity: nil, encryptionPreference: .required)
        newSession.delegate = self
        myPeerID = peerID
        session = newSession
        peersByEndpointId.removeAll()
        endpointIdsByPeer.removeAll()
        pendingInvitations.removeAll()
        connectedEndpointIds.removeAll()
        return newSession
    }

    private func serviceType(forServiceId serviceId: String) -> String {
        if let known = NearbyMultipeerBridge.serviceTypeByServiceId[serviceId] { return known }
        // Repli — ne doit normalement jamais arriver (voir table ci-dessus), tronqué pour rester
        // dans la limite Bonjour de 15 caractères.
        let sanitized = serviceId.lowercased().filter { $0.isLetter || $0.isNumber }
        return "bno-" + sanitized.suffix(11)
    }

    private func startAdvertising(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        guard let args = call.arguments as? [String: Any],
              let nickname = args["userNickName"] as? String,
              let serviceId = args["serviceId"] as? String else {
            result(false); return
        }
        isAdvertiserRole = true
        _ = resetSession(nickname: nickname)
        guard let peerID = myPeerID else { result(false); return }
        let newAdvertiser = MCNearbyServiceAdvertiser(peer: peerID, discoveryInfo: nil, serviceType: serviceType(forServiceId: serviceId))
        newAdvertiser.delegate = self
        advertiser = newAdvertiser
        newAdvertiser.startAdvertisingPeer()
        result(true)
    }

    private func stopAdvertising() {
        advertiser?.stopAdvertisingPeer()
        advertiser = nil
    }

    private func startDiscovery(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        guard let args = call.arguments as? [String: Any],
              let nickname = args["userNickName"] as? String,
              let serviceId = args["serviceId"] as? String else {
            result(false); return
        }
        isAdvertiserRole = false
        _ = resetSession(nickname: nickname)
        guard let peerID = myPeerID else { result(false); return }
        let newBrowser = MCNearbyServiceBrowser(peer: peerID, serviceType: serviceType(forServiceId: serviceId))
        newBrowser.delegate = self
        browser = newBrowser
        newBrowser.startBrowsingForPeers()
        result(true)
    }

    private func stopDiscovery() {
        browser?.stopBrowsingForPeers()
        browser = nil
    }

    private func stopAllEndpoints() {
        // Sans ceci, une connexion Bluetooth/Wifi restait active côté natif après avoir quitté la
        // partie — même raisonnement que `Nearby().stopAllEndpoints()` côté Android (voir
        // NearbyComms.dispose).
        session?.disconnect()
        session = nil
        advertiser?.stopAdvertisingPeer()
        advertiser = nil
        browser?.stopBrowsingForPeers()
        browser = nil
        myPeerID = nil
        peersByEndpointId.removeAll()
        endpointIdsByPeer.removeAll()
        pendingInvitations.removeAll()
        connectedEndpointIds.removeAll()
    }

    private func requestConnection(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        guard let args = call.arguments as? [String: Any],
              let endpointId = args["endpointId"] as? String,
              let peerID = peersByEndpointId[endpointId],
              let browser = browser,
              let session = session else {
            result(false); return
        }
        browser.invitePeer(peerID, to: session, withContext: nil, timeout: 30)
        // MultipeerConnectivity ne donne, côté "inviteur", aucune étape intermédiaire équivalente à
        // onConnectionInitiated (seul l'invité choisit d'accepter/refuser) — on l'émet quand même
        // ici pour respecter le contrat attendu côté Dart (voir
        // *_nearby_connect_screen.dart._onConnectionInitiated), avec l'identité déjà connue depuis
        // onEndpointFound.
        emit([
            "method": "dis.onConnectionInitiated",
            "endpointId": endpointId,
            "endpointName": peerID.displayName,
            "authenticationToken": "",
            "isIncomingConnection": false,
        ])
        result(true)
    }

    private func acceptConnection(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        guard let args = call.arguments as? [String: Any],
              let endpointId = args["endpointId"] as? String else {
            result(false); return
        }
        if let handler = pendingInvitations.removeValue(forKey: endpointId), let session = session {
            // Côté hôte (advertiser) : accepte réellement l'invitation en attente — c'est CE moment
            // qui déclenche la connexion MultipeerConnectivity, pas la réception de l'invitation
            // elle-même (voir advertiser(_:didReceiveInvitationFromPeer:...)).
            handler(true, session)
        }
        // Côté invité (discoverer) : rien à accepter nativement (déjà invité via requestConnection) —
        // la confirmation réelle (CONNECTED) arrive via le délégué de session, pas ici.
        result(true)
    }

    private func rejectConnection(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        guard let args = call.arguments as? [String: Any],
              let endpointId = args["endpointId"] as? String else {
            result(false); return
        }
        if let handler = pendingInvitations.removeValue(forKey: endpointId) {
            handler(false, nil)
        } else if let peerID = peersByEndpointId[endpointId] {
            // Côté invité : aucune API pour annuler une invitation déjà envoyée — en pratique jamais
            // emprunté (voir NearbyIdentity : l'identité est déjà vérifiée avant même d'appeler
            // requestConnection côté invité), on coupe la session par sécurité.
            session?.cancelConnectPeer(peerID)
        }
        result(true)
    }

    private func sendBytesPayload(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
        guard let args = call.arguments as? [String: Any],
              let endpointId = args["endpointId"] as? String,
              let bytes = args["bytes"] as? FlutterStandardTypedData,
              let peerID = peersByEndpointId[endpointId],
              let session = session else {
            result(nil); return
        }
        do {
            try session.send(bytes.data, toPeers: [peerID], with: .reliable)
        } catch {
            NSLog("NearbyMultipeerBridge: échec envoi payload — \(error)")
        }
        result(nil)
    }

    private func endpointId(for peerID: MCPeerID) -> String {
        if let existing = endpointIdsByPeer[peerID] { return existing }
        let id = UUID().uuidString
        endpointIdsByPeer[peerID] = id
        peersByEndpointId[id] = peerID
        return id
    }

    // MARK: - MCNearbyServiceAdvertiserDelegate (côté hôte)

    func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didReceiveInvitationFromPeer peerID: MCPeerID, withContext context: Data?, invitationHandler: @escaping (Bool, MCSession?) -> Void) {
        let endpoint = endpointId(for: peerID)
        pendingInvitations[endpoint] = invitationHandler
        emit([
            "method": "ad.onConnectionInitiated",
            "endpointId": endpoint,
            "endpointName": peerID.displayName,
            "authenticationToken": "",
            "isIncomingConnection": true,
        ])
    }

    func advertiser(_ advertiser: MCNearbyServiceAdvertiser, didNotStartAdvertisingPeer error: Error) {
        NSLog("NearbyMultipeerBridge: échec démarrage advertising — \(error)")
    }

    // MARK: - MCNearbyServiceBrowserDelegate (côté invité)

    func browser(_ browser: MCNearbyServiceBrowser, foundPeer peerID: MCPeerID, withDiscoveryInfo info: [String: String]?) {
        let endpoint = endpointId(for: peerID)
        emit([
            "method": "dis.onEndpointFound",
            "endpointId": endpoint,
            "endpointName": peerID.displayName,
            "serviceId": browser.serviceType,
        ])
    }

    func browser(_ browser: MCNearbyServiceBrowser, lostPeer peerID: MCPeerID) {
        guard let endpoint = endpointIdsByPeer[peerID] else { return }
        emit(["method": "dis.onEndpointLost", "endpointId": endpoint])
    }

    func browser(_ browser: MCNearbyServiceBrowser, didNotStartBrowsingForPeers error: Error) {
        NSLog("NearbyMultipeerBridge: échec démarrage discovery — \(error)")
    }

    // MARK: - MCSessionDelegate

    func session(_ session: MCSession, peer peerID: MCPeerID, didChange state: MCSessionState) {
        let endpoint = endpointId(for: peerID)
        let prefix = isAdvertiserRole ? "ad" : "dis"
        switch state {
        case .connected:
            connectedEndpointIds.insert(endpoint)
            emit(["method": "\(prefix).onConnectionResult", "endpointId": endpoint, "statusCode": 0]) // Status.CONNECTED
        case .notConnected:
            if connectedEndpointIds.remove(endpoint) != nil {
                emit(["method": "\(prefix).onDisconnected", "endpointId": endpoint])
            } else {
                emit(["method": "\(prefix).onConnectionResult", "endpointId": endpoint, "statusCode": 1]) // Status.REJECTED
            }
        case .connecting:
            break
        @unknown default:
            break
        }
    }

    func session(_ session: MCSession, didReceive data: Data, fromPeer peerID: MCPeerID) {
        let endpoint = endpointId(for: peerID)
        let payloadId = nextPayloadId
        nextPayloadId += 1
        emit([
            "method": "onPayloadReceived",
            "endpointId": endpoint,
            "type": 1, // PayloadType.BYTES
            "bytes": FlutterStandardTypedData(bytes: data),
            "payloadId": payloadId,
        ])
    }

    // Jamais déclenchés par cette app (seuls des payloads BYTES sont envoyés, voir
    // sendBytesPayload) — requis par le protocole MCSessionDelegate malgré tout.
    func session(_ session: MCSession, didReceive stream: InputStream, withName streamName: String, fromPeer peerID: MCPeerID) {}
    func session(_ session: MCSession, didStartReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, with progress: Progress) {}
    func session(_ session: MCSession, didFinishReceivingResourceWithName resourceName: String, fromPeer peerID: MCPeerID, at localURL: URL?, withError error: Error?) {}
}
