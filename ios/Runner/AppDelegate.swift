import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    GeneratedPluginRegistrant.register(with: self)
    // Pont "présentiel connecté" (mode Bluetooth/Wifi direct des 7 jeux) pour iOS, voir
    // NearbyMultipeerBridge.swift — le plugin Dart nearby_connections n'a pas d'implémentation
    // iOS, celle-ci répond aux mêmes canaux via MultipeerConnectivity.
    if let registrar = self.registrar(forPlugin: "NearbyMultipeerBridge") {
      NearbyMultipeerBridge.register(with: registrar)
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }
}
