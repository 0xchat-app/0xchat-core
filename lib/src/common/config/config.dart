/// 0xchat config based on relay events
/// 1.DNS configs 2.Discovery configs

import 'dart:convert';

import 'package:chatcore/chat-core.dart';
import 'package:isar/isar.dart' hide Filter;
import 'package:nostr_core_dart/nostr.dart';

enum EOnionHostOption { no, whenAvailable, required }

class ProxySettings {
  bool turnOnProxy;
  String socksProxyHost;
  int socksProxyPort;
  EOnionHostOption onionHostOption;

  ProxySettings({
    this.turnOnProxy = false,
    this.socksProxyHost = '127.0.0.1',
    this.socksProxyPort = 9050,
    this.onionHostOption = EOnionHostOption.whenAvailable,
  });

  Map<String, dynamic> toJson() {
    return {
      'turnOnProxy': turnOnProxy,
      'socksProxyHost': socksProxyHost,
      'socksProxyPort': socksProxyPort,
      'onionHostOption': onionHostOption.index,
    };
  }

  factory ProxySettings.fromJson(Map<String, dynamic> json) {
    return ProxySettings(
      turnOnProxy: json['turnOnProxy'],
      socksProxyHost: json['socksProxyHost'],
      socksProxyPort: json['socksProxyPort'],
      onionHostOption: EOnionHostOption.values[json['onionHostOption']],
    );
  }

  String toJsonString() {
    final jsonData = toJson();
    return jsonEncode(jsonData);
  }

  factory ProxySettings.fromJsonString(String jsonString) {
    final Map<String, dynamic> jsonData = jsonDecode(jsonString);
    return ProxySettings.fromJson(jsonData);
  }
}

class Config {
  /// singleton
  Config._internal();

  factory Config() => sharedInstance;
  static final Config sharedInstance = Config._internal();

  Map<String, ConfigDBISAR> configs = {};
  ProxySettings? proxySettings;

  // recommendChannels config
  List<String> recommendChannels = [
    'db0c7f767e730c71e008ca674094fd6446abc4404a5a04197f5516779f627752',
    '25e5c82273a271cb1a840d0060391a0bf4965cafeb029d5ab55350b418953fbb',
    '40b50ef7e5c83e12b106e45c4646a07c722e08676455cd6e796e7ae1c82ac5f5'
  ];
  // Relays are dialed by the name in their URL. There used to be a map here
  // that swapped some names for fixed IP addresses before dialing (the 0xchat
  // relay, group relay, mint, API and :9090 push server). Those servers are
  // gone and their addresses were given back to AWS, which can hand them to
  // anyone, so an installed app would have connected to a stranger's machine.
  final String _serverPubkey = '093dff31a87bbf838c54fd39ff755e72b38bd6b7975c670c0f2633fa7c54ddd0';
  final String configD = '0xchat-config';
  final String privateRelayApiBaseUrl = 'https://relay.xchat.chat';

  Future<void> initConfig() async {
    // subscript friend requests
    Connect.sharedInstance.addConnectStatusListener((relay, ConnectStatus status, relayKinds) async {
      if (status == ConnectStatus.open &&
          Account.sharedInstance.me != null &&
          relayKinds.contains(RelayKind.general)) {
        _loadConfigFromRelay(relay: relay);
      }
    });
    await _loadConfig();
  }

  Future<void> _loadConfig() async {
    await _loadConfigFromDB();
    _loadConfigFromRelay();
  }

  Future<void> _loadConfigFromDB() async {
    final isar = DBISAR.sharedInstance.isar;
    List<Object?> maps = isar.configDBISARs.where().findAll();
    configs = {for (var configDB in maps) (configDB as ConfigDBISAR).d: configDB};
    _setConfig();
    _loadProxy();
  }

  void _loadConfigFromRelay({String? relay}) {
    Map<String, List<Filter>> subscriptions = {};
    Filter f = Filter(kinds: [30078], d: [configD], authors: [_serverPubkey], limit: 1);

    if (relay == null) {
      for (var r in Connect.sharedInstance.relays()) {
        subscriptions[r] = [f];
      }
    } else {
      subscriptions[relay] = [f];
    }

    Connect.sharedInstance.addSubscriptions(subscriptions, eventCallBack: (event, relay) {
      switch (event.kind) {
        case 30078:
          _handleAppData(event);
          break;
        default:
          LogUtils.v(() => 'config unhandled message ${event.toJson()}');
          break;
      }
    });
  }

  Future<void> _handleAppData(Event event) async {
    // The `authors` field in the subscription filter is only a request to the
    // relay, not a check: a hostile relay can return a 30078 event signed by
    // any key, so anything not from the server key is dropped here.
    if (event.pubkey != _serverPubkey) {
      LogUtils.w(() => 'config event from unexpected author ${event.pubkey} ignored');
      return;
    }
    AppData appData = Nip78.decodeAppData(event);
    // if (appData.d == null) return;
    // if (event.createdAt <= (configs[appData.d]?.time ?? 0)) return;
    ConfigDBISAR configDB = ConfigDBISAR(
        d: appData.d ?? '',
        eventId: event.id,
        time: appData.createAt,
        configJson: appData.content,
        proxyJson: proxySettings?.toJsonString() ?? '');
    configs[configDB.d] = configDB;
    _setConfig();
    await DBISAR.sharedInstance.saveToDB(configDB);
  }

  void _setConfig() {
    String? json = configs[configD]?.configJson;
    if (json != null) {
      Map map = jsonDecode(json);
      // The event also carried addresses for the 0xchat relay, API, mint and
      // group relay (wssdnsnew, httpsdnsnew, mintdnsnew, wssgroupdns). Those
      // servers are shut down and nothing publishes the event any more, but a
      // copy saved on a phone could still hold the old IPs, so they are not
      // applied.
      List<String>? channels =
          (map['recommendChannels'] as List<dynamic>?)?.map((item) => item.toString()).toList();
      if (channels != null) recommendChannels = channels;
    }
  }

  void _loadProxy() {
    String? json = configs[configD]?.proxyJson;
    if (json != null) {
      try {
        proxySettings = ProxySettings.fromJsonString(json);
      } catch (_) {
        proxySettings = ProxySettings(turnOnProxy: false);
      }
    }
  }

  ProxySettings getProxy() {
    return proxySettings ?? ProxySettings(turnOnProxy: false);
  }

  Future<void> setProxy(ProxySettings setting) async {
    proxySettings = setting;
    configs[configD] ??= ConfigDBISAR(d: configD);
    configs[configD]!.proxyJson = proxySettings!.toJsonString();
    await DBISAR.sharedInstance.saveToDB(configs[configD]!);
    await Connect.sharedInstance.resetConnection();
  }
}
