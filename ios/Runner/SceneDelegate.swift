import Flutter
import UIKit

/// Requis depuis iOS 27 : sans cette classe (déclarée dans Info.plist via
/// UIApplicationSceneManifest), l'app plante immédiatement au lancement avec
/// EXC_BREAKPOINT / "UIApplicationEvaluateRuntimeIssueForNoSceneLifecycleAdoption"
/// — iOS exige désormais l'adoption du cycle de vie "Scene" (voir rapports de
/// crash TestFlight build 1.1.0+8/+9, iPhone 11 sous iPhone OS 27.0.1).
class SceneDelegate: FlutterSceneDelegate {

}
