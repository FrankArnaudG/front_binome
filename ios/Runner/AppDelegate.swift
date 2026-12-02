import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  // Avec le cycle de vie "Scene" (voir SceneDelegate.swift, requis par iOS 27), le moteur
  // Flutter n'existe plus au moment de didFinishLaunchingWithOptions : l'enregistrement des
  // plugins doit attendre sa création ici.
  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    // Pont "présentiel connecté" (mode Bluetooth/Wifi direct des 7 jeux) pour iOS, voir
    // NearbyMultipeerBridge.swift — le plugin Dart nearby_connections n'a pas d'implémentation
    // iOS, celle-ci répond aux mêmes canaux via MultipeerConnectivity.
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "NearbyMultipeerBridge") {
      NearbyMultipeerBridge.register(with: registrar)
    }
  }
}
