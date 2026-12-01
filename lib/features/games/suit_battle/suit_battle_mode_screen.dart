import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'dart:io' show Platform;

import 'package:google_fonts/google_fonts.dart';
import 'package:showcaseview/showcaseview.dart';

import '../../../core/api_client.dart';
import '../../../l10n/locale_scope.dart';
import '../../../models/app_user.dart';
import '../../../models/game.dart';
import '../../../models/game_trial_status.dart';
import '../../../theme/theme_palette.dart';
import '../../../theme/theme_scope.dart';
import '../../../theme/themed_background.dart';
import '../../box/box_scope.dart';
import '../game_guide_storage.dart';
import '../game_invite_waiting_screen.dart';
import '../game_service.dart';
import '../widgets/game_mode_info_sheet.dart';
import 'suit_battle_difficulty_screen.dart';
import 'suit_battle_engine.dart';
import 'suit_battle_nearby_connect_screen.dart';

enum SuitBattleMode { remote, nearby }

const _kSuitBattleGuideKey = 'suit_battle';

/// Démarre une partie à distance et pousse l'écran d'attente d'invitation
/// — fonction autonome pour rester rappelable depuis
/// [SuitBattleBoardScreen] pour "Rejouer", même principe que
/// startWarCardAndPush. Contrairement à "Bataille", ce jeu n'offre PAS de
/// mode pass-and-play (voir demande utilisateur : seuls "à distance" et
/// "présentiel connecté" pour cette v1). [deckSize] est le PALIER choisi
/// sur [SuitBattleDifficultyScreen] (voir SuitBattleEngine.levels — "on
/// peut jouer plusieurs niveaux de difficulté comme dans Bataille. pas
/// seulement 52 cartes", voir demande utilisateur).
Future<void> startSuitBattleAndPush(
  BuildContext context, {
  required Game game,
  required AppUser user,
  int deckSize = SuitBattleEngine.deckSize,
  bool replaceCurrent = false,
}) async {
  final box = BoxScope.of(context).currentBox;
  final partner = box?.partnerOf(user.id);
  if (partner == null) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(LocaleScope.t(context, 'memory_no_partner'))),
      );
    }
    return;
  }

  try {
    final invite = await GameService.instance.createGameInvite(
      game.id,
      sessionType: 'suit_battle',
      payload: {'deck_size': deckSize},
    );
    if (!context.mounted) return;
    final route = MaterialPageRoute<void>(builder: (_) => GameInviteWaitingScreen(invite: invite, user: user));
    if (replaceCurrent) {
      Navigator.of(context).pushReplacement(route);
    } else {
      Navigator.of(context).push(route);
    }
  } on ApiException catch (e) {
    if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
  }
}

/// Premier écran du "Jeu de Carte Classique" — choix du mode, même style
/// que les autres jeux (copie structurelle conforme), mais seulement 2
/// tuiles (voir doc de [startSuitBattleAndPush]).
class SuitBattleModeScreen extends StatefulWidget {
  final Game game;
  final AppUser user;

  const SuitBattleModeScreen({super.key, required this.game, required this.user});

  @override
  State<SuitBattleModeScreen> createState() => _SuitBattleModeScreenState();
}

class _SuitBattleModeScreenState extends State<SuitBattleModeScreen> {
  // iOS utilise MultipeerConnectivity (voir ios/Runner/NearbyMultipeerBridge.swift) derrière le
  // même plugin Dart nearby_connections — mais ne peut se connecter qu'à un AUTRE iPhone, jamais à
  // un Android (protocoles natifs non interopérables, voir demande utilisateur).
  bool get _nearbySupported => !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  Map<String, int>? _economyRate;
  GameTrialStatus? _trialStatus;

  // Guide pas-à-pas (même principe que MemoryGameModeScreen) — une bulle
  // par tuile, automatique la première fois, rejouable via le "?". Seulement
  // 2 tuiles ici (voir doc de classe : pas de pass-and-play pour ce jeu).
  final _remoteTileKey = GlobalKey();
  final _nearbyTileKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    _loadEconomyRate();
    _loadTrialStatus();
    _maybeStartGuideAutomatically();
  }

  Future<void> _maybeStartGuideAutomatically() async {
    final seen = await GameGuideStorage.instance.hasSeen(widget.user.id, _kSuitBattleGuideKey);
    if (seen || !mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) => _startGuide());
  }

  void _startGuide() {
    ShowcaseView.get().startShowCase([_remoteTileKey, _nearbyTileKey]);
    GameGuideStorage.instance.markSeen(widget.user.id, _kSuitBattleGuideKey);
  }

  Future<void> _loadTrialStatus() async {
    try {
      final status = await GameService.instance.fetchGameTrialStatus();
      if (mounted) setState(() => _trialStatus = status);
    } catch (_) {
      // Best-effort — l'écran reste utilisable sans ce détail.
    }
  }

  Future<void> _loadEconomyRate() async {
    try {
      final rate = await GameService.instance.fetchGameEconomyRate();
      if (mounted) setState(() => _economyRate = rate);
    } catch (_) {
      // Best-effort — l'écran reste utilisable sans ce détail.
    }
  }

  String _formatMinutes(int totalMinutes) {
    final hours = totalMinutes ~/ 60;
    final minutes = totalMinutes % 60;
    if (hours <= 0) return '${minutes}min';
    if (minutes == 0) return '${hours}h';
    return '${hours}h${minutes.toString().padLeft(2, '0')}';
  }

  String get _remoteInfoText {
    final rate = _economyRate;
    const base =
        "Jouez en temps réel avec votre binôme, où qu'il ou elle soit dans le monde. Vous pouvez aussi communiquer par message, audio ou vidéo pendant la partie.";
    if (rate == null) return base;
    final minutesPerCoin = rate['minutes_per_coin'] ?? 8;
    return '$base\n\nCe mode est facturé au temps de jeu : 1 Token équivaut à $minutesPerCoin minutes, '
        'soit environ ${_formatMinutes(15 * minutesPerCoin)} pour 15 Tokens.';
  }

  // Voir demande utilisateur : "rendre l'option bluetooth gratuite partout comme l'option un
  // telephone" — plus de coût ni d'essai gratuit à annoncer, ce mode est simplement gratuit.
  static const String _nearbyInfoText =
      "Ce mode se joue sans connexion internet, en direct entre les deux téléphones (Bluetooth ou Wifi Direct). "
      "Pratique quand vous êtes ensemble mais sans réseau disponible. Il est gratuit.";

  // Voir demande utilisateur : "on peut jouer plusieurs niveaux de
  // difficulté comme dans Bataille" — passe d'abord par l'écran de choix
  // du format, copie structurelle conforme de
  // WarCardModeScreen._goToDifficulty.
  void _goToDifficulty() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => SuitBattleDifficultyScreen(game: widget.game, user: widget.user),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = ThemeScope.paletteOf(context);
    final localeCode = LocaleScope.of(context).current.code;

    return Scaffold(
      backgroundColor: theme.background,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        systemOverlayStyle: theme.statusBarOverlayStyle,
        foregroundColor: theme.textOnBackground,
        title: Text(
          widget.game.nameFor(localeCode),
          style: GoogleFonts.poppins(fontWeight: FontWeight.w700, color: theme.textOnBackground),
        ),
        actions: [
          IconButton(icon: const Icon(Icons.help_outline_rounded), tooltip: 'Revoir le guide', onPressed: _startGuide),
        ],
      ),
      body: ThemedBackground(
        child: SafeArea(
          child: ListView(
                  padding: const EdgeInsets.all(20),
                  children: [
                    Text(
                      LocaleScope.t(context, 'memory_mode_title'),
                      style: GoogleFonts.poppins(fontSize: 17, fontWeight: FontWeight.w700, color: theme.textOnBackground),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      LocaleScope.t(context, 'memory_mode_subtitle'),
                      style: GoogleFonts.nunito(fontSize: 13, color: theme.textOnBackgroundMuted),
                    ),
                    const SizedBox(height: 20),
                    Showcase(
                      key: _remoteTileKey,
                      title: 'Mode à distance',
                      description:
                          "Joue en temps réel avec ton binôme, où qu'il ou elle soit. Vous pouvez aussi vous parler pendant la partie.",
                      targetBorderRadius: BorderRadius.circular(20),
                      child: _ModeTile(
                        theme: theme,
                        icon: Icons.wifi_rounded,
                        title: LocaleScope.t(context, 'memory_mode_remote_title'),
                        subtitle: LocaleScope.t(context, 'memory_mode_remote_subtitle'),
                        trialBubbleText: GameService.trialAnnouncementText(_trialStatus),
                        infoText: _remoteInfoText,
                        onTap: _goToDifficulty,
                      ),
                    ),
                    const SizedBox(height: 14),
                    Showcase(
                      key: _nearbyTileKey,
                      title: 'Mode présentiel connecté',
                      description:
                          "Vous êtes ensemble, sans internet. Les deux téléphones se connectent directement en Bluetooth ou Wifi.",
                      targetBorderRadius: BorderRadius.circular(20),
                      child: _ModeTile(
                        theme: theme,
                        icon: Icons.bluetooth_rounded,
                        title: LocaleScope.t(context, 'memory_mode_nearby_title'),
                        subtitle: _nearbySupported
                            ? LocaleScope.t(context, 'memory_mode_nearby_subtitle')
                            : LocaleScope.t(context, 'memory_mode_nearby_unsupported'),
                        locked: !_nearbySupported,
                        infoText: _nearbyInfoText,
                        onTap: _nearbySupported
                            ? () => Navigator.of(context).push(
                                  MaterialPageRoute(
                                    builder: (_) => SuitBattleNearbyConnectScreen(game: widget.game, user: widget.user),
                                  ),
                                )
                            : null,
                      ),
                    ),
                  ],
                ),
        ),
      ),
    );
  }
}

class _ModeTile extends StatelessWidget {
  final ThemePalette theme;
  final IconData icon;
  final String title;
  final String subtitle;
  final bool locked;
  final String? infoText;
  // Voir demande utilisateur : le texte d'essai gratuit ("Vous avez 2h
  // d'essai gratuit"/"Essai gratuit épuisé") s'affiche désormais en bulle
  // flottante au-dessus de la tuile, SANS jamais remplacer le sous-titre
  // normal (contrairement à l'ancienne version).
  final String? trialBubbleText;
  final VoidCallback? onTap;

  const _ModeTile({
    required this.theme,
    required this.icon,
    required this.title,
    required this.subtitle,
    this.locked = false,
    this.infoText,
    this.trialBubbleText,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Opacity(
          opacity: locked ? 0.5 : 1,
          child: Material(
            color: theme.surface.withValues(alpha: theme.isDark ? 0.5 : 0.75),
            borderRadius: BorderRadius.circular(20),
            child: InkWell(
              borderRadius: BorderRadius.circular(20),
              onTap: onTap,
              child: Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: theme.primary.withValues(alpha: 0.3)),
                ),
                child: Row(
                  children: [
                    Container(
                      width: 52,
                      height: 52,
                      decoration: BoxDecoration(
                        gradient: LinearGradient(colors: [theme.primary, theme.secondary]),
                        borderRadius: BorderRadius.circular(16),
                      ),
                      child: Icon(icon, color: Colors.white, size: 24),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            title,
                            style: GoogleFonts.poppins(fontWeight: FontWeight.w700, fontSize: 15, color: theme.textOnBackground),
                          ),
                          const SizedBox(height: 2),
                          Text(subtitle, style: GoogleFonts.nunito(fontSize: 12, color: theme.textOnBackgroundMuted)),
                        ],
                      ),
                    ),
                    if (!locked) Icon(Icons.chevron_right_rounded, color: theme.textOnBackgroundMuted, size: 22),
                  ],
                ),
              ),
            ),
          ),
        ),
        if (infoText != null) GameModeInfoIcon(theme: theme, title: 'Mode $title', text: infoText!),
        if (trialBubbleText != null)
          Positioned(
            top: -10,
            left: 16,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
              decoration: BoxDecoration(
                color: theme.primary,
                borderRadius: BorderRadius.circular(999),
                boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.15), blurRadius: 4, offset: const Offset(0, 2))],
              ),
              child: Text(
                trialBubbleText!,
                style: const TextStyle(color: Colors.white, fontSize: 10, fontWeight: FontWeight.w700),
              ),
            ),
          ),
      ],
    );
  }
}
