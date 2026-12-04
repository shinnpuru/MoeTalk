import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart' show HapticFeedback;
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:shared_preferences/shared_preferences.dart'; // ignore: depend_on_referenced_packages
import 'package:url_launcher/url_launcher_string.dart' show launchUrlString;
import 'chatview.dart';
import 'configpage.dart';
import 'app_version.dart';
import 'notifications.dart';
import 'popups.dart';
import 'prompteditor.dart';
import 'theme.dart';
import 'history.dart';
import 'openai.dart';
import 'storage.dart';
import 'utils.dart';
import 'webdav.dart';
import 'msgeditor.dart';
import 'aidraw.dart';
import 'formatconfig.dart';
import 'display_settings_defaults.dart';
import 'vitsconfig.dart';
import 'vits.dart';
import 'aidrawconfig.dart';
import 'i18n.dart';
import 'chatview.dart' show displaySettings;
import 'avatar_image.dart';
import 'generation_queue_view.dart';
import 'media_image.dart';

final ValueNotifier<ThemeMode> themeModeNotifier =
    ValueNotifier(ThemeMode.system);
final ValueNotifier<int> displaySettingsVersion = ValueNotifier(0);
final ValueNotifier<int> appReloadVersion = ValueNotifier(0);

main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await _loadAppPreferences();
  runApp(const MoetalkApp());
}

Future<void> _loadAppPreferences() async {
  final prefs = await SharedPreferences.getInstance();
  // 读取保存的主题设置
  final saved = prefs.getString('theme_mode');
  if (saved == 'light') {
    themeModeNotifier.value = ThemeMode.light;
  } else if (saved == 'dark') {
    themeModeNotifier.value = ThemeMode.dark;
  } else {
    themeModeNotifier.value = ThemeMode.system;
  }
  // 读取显示设置
  displaySettings.fontSize =
      prefs.getDouble('display_font_size') ?? defaultDisplayFontSize;
  displaySettings.textColorHex =
      prefs.getString('display_text_color') ?? defaultDisplayTextColorHex;
  displaySettings.nameColorHex =
      prefs.getString('display_name_color') ?? defaultDisplayNameColorHex;
  displaySettings.textOutline =
      prefs.getBool('display_text_outline') ?? defaultDisplayTextOutline;
  displaySettings.outlineWidth =
      prefs.getDouble('display_outline_width') ?? defaultDisplayOutlineWidth;
  displaySettings.outlineColorHex =
      prefs.getString('display_outline_color') ?? defaultDisplayOutlineColorHex;
}

Future<void> reloadApplicationAfterRestore() async {
  await _loadAppPreferences();
  appReloadVersion.value++;
}

class MoetalkApp extends StatelessWidget {
  const MoetalkApp({super.key});

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<int>(
      valueListenable: appReloadVersion,
      builder: (context, reloadVersion, child) {
        return ValueListenableBuilder<ThemeMode>(
          valueListenable: themeModeNotifier,
          builder: (context, mode, child) {
            return MaterialApp(
              key: ValueKey(reloadVersion),
              title: 'MoeTalk',
              home: const MainPage(),
              theme: lightTheme,
              darkTheme: darkTheme,
              themeMode: mode,
            );
          },
        );
      },
    );
  }
}

class MainPage extends StatefulWidget {
  const MainPage({super.key});

  @override
  MainPageState createState() => MainPageState();
}

class MainPageState extends State<MainPage> with WidgetsBindingObserver {
  int _currentIndex = 0;
  bool _isListViewMode = true; // true for list view, false for single view
  int _singleViewIndex = 0;
  bool _isFullScreen = false; // Add a state variable to control fullscreen mode
  bool _isAutoVoice = false;
  bool _isAutoDraw = false;
  bool _isAutoInspire = false;
  bool _showInputBar = false; // 输入框展开/收起
  int _displaySettingsKey = 0; // 递增以强制重建 chat 页面

  // Chat page variables
  final fn = FocusNode();
  final textController = TextEditingController();
  final scrollController = ScrollController();
  final notification = NotificationHelper();
  String studentName = "";
  String avatar = "";
  String userName = "";
  DecorationImage? backgroundImage;
  Config config = Config(name: "", baseUrl: "", apiKey: "", model: "");
  String userMsg = "";
  bool inputLock = false;
  bool keyboardOn = false;
  bool isForeground = true;
  bool isAutoNotification = false;
  bool _isToolsExpanded = false;
  String? _characterStatus;
  int? _statusConversationVersion;
  List<Message> messages = [];
  List<List<String>> historys = [];
  List<List<String>> currentStories = [];
  String? _backgroundReference;
  double _backgroundDragDistance = 0;
  Future<void> _storySelectionWrite = Future<void>.value();

  List<Message> get storyContext =>
      currentStories.expand((story) => jsonToMsg(story[2])).toList();

  void _useBackground(String reference, {bool isAvatar = false}) {
    _backgroundReference = isAvatar ? null : reference;
    backgroundImage = DecorationImage(
      image: isAvatar
          ? avatarImageProvider(reference)
          : mediaImageProvider(reference),
      fit: BoxFit.cover,
      colorFilter: ColorFilter.mode(
          Colors.white.withValues(alpha: 0.8), BlendMode.dstATop),
    );
  }

  void _cycleBackground(int direction) {
    final images = messages
        .where((m) => m.type == Message.image)
        .map((m) => m.message)
        .where((ref) => ref.trim().isNotEmpty)
        .toSet()
        .toList();
    if (images.isEmpty) return;
    final current = images.indexOf(_backgroundReference ?? '');
    final next = current < 0
        ? (direction > 0 ? 0 : images.length - 1)
        : (current + direction) % images.length;
    setState(() => _useBackground(images[next]));
  }

  int _skipImageMessages(int index) {
    for (var next = index + 1; next < messages.length; next++) {
      if (messages[next].type != Message.image) return next;
    }
    for (var previous = index - 1; previous >= 0; previous--) {
      if (messages[previous].type != Message.image) return previous;
    }
    return index;
  }

  void _toggleStory(List<String> story) {
    setState(() {
      _invalidateConversation();
      if (currentStories.any((item) => item[1] == story[1])) {
        currentStories.removeWhere((item) => item[1] == story[1]);
      } else {
        currentStories.add(story);
      }
    });
    final ids = currentStories.map((story) => story[1]).toList();
    _storySelectionWrite = _storySelectionWrite.catchError((Object error) {
      debugPrint('Previous story selection write failed: $error');
    }).then((_) => setEnabledStoryIds(ids));
  }

  List<List<String>> students = [];
  final Map<String, ImageProvider> _avatarImageCache = {};
  final Map<String, String> _voiceCache = {};
  final Map<String, Future<String?>> _voiceRequests = {};
  Future<void> _tempHistoryWrite = Future<void>.value();
  Future<void> _characterSwitchWrite = Future<void>.value();
  int _conversationVersion = 0;
  // Changes only when the conversation is invalidated, so sibling reply and
  // draw tasks can append results without cancelling each other.
  int _conversationEpoch = 0;
  int _replyOperation = 0;
  int _inspireOperation = 0;
  int _drawOperation = 0;
  int _statusOperation = 0;
  int _welcomeOperation = 0;
  int _voiceOperation = 0;
  int _historyRefreshOperation = 0;
  int _studentRefreshOperation = 0;
  int _characterSwitchOperation = 0;
  bool _isInspiring = false;
  bool _isDrawing = false;
  bool _isGettingStatus = false;
  bool _isWelcoming = false;

  List<Message> _copyMessages(Iterable<Message> source) => source
      .map((message) => Message(message: message.message, type: message.type))
      .toList();

  void _invalidateConversation() {
    _conversationVersion++;
    _conversationEpoch++;
    _replyOperation++;
    _inspireOperation++;
    _drawOperation++;
    _statusOperation++;
    _welcomeOperation++;
    _voiceOperation++;
    unawaited(stopAudio());
    inputLock = false;
    _isInspiring = false;
    _isDrawing = false;
    _isGettingStatus = false;
    _isWelcoming = false;
    _characterStatus = I18n.t('no_status');
    _statusConversationVersion = null;
  }

  bool _isCurrentConversation(int version) =>
      mounted && version == _conversationVersion;

  bool _isCurrentConversationEpoch(int epoch) =>
      mounted && epoch == _conversationEpoch;

  Future<void> _saveTempHistory() {
    final snapshot = msgListToJson(_copyMessages(messages));
    _tempHistoryWrite = _tempHistoryWrite.catchError((Object error) {
      debugPrint('Previous temporary history write failed: $error');
    }).then((_) => setTempHistory(snapshot));
    return _tempHistoryWrite;
  }

  Future<Route<dynamic>> _showProgressDialog(String message) {
    final routeReady = Completer<Route<dynamic>>();
    unawaited(showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        final route = ModalRoute.of(dialogContext)!;
        if (!routeReady.isCompleted) routeReady.complete(route);
        return AlertDialog(
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const CircularProgressIndicator(),
              const SizedBox(height: 16),
              Text(message),
            ],
          ),
        );
      },
    ));
    return routeReady.future;
  }

  void _closeDialogRoute(Route<dynamic>? route) {
    if (route != null && route.isActive && mounted) {
      Navigator.of(context, rootNavigator: true).removeRoute(route);
    }
  }

  Future<void> _refreshHistoryList() async {
    final operation = ++_historyRefreshOperation;
    final results = await getHistorys();
    if (!mounted || operation != _historyRefreshOperation) return;
    results.sort((a, b) => int.parse(b[1]).compareTo(int.parse(a[1])));
    setState(() {
      historys = results;
      currentStories = [
        for (final selected in currentStories)
          for (final story in results)
            if (story[1] == selected[1]) story
      ];
    });
  }

  Future<void> _refreshStudentList() async {
    final operation = ++_studentRefreshOperation;
    final results = await getStudents();
    if (!mounted || operation != _studentRefreshOperation) return;
    results.sort((a, b) => a[0].compareTo(b[0]));
    setState(() => students = results);
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    getLanguage().then((lang) {
      if (mounted) {
        setState(() {
          I18n.locale = lang;
          _characterStatus = I18n.t('no_status');
        });
        getTempHistory().then((msg) {
          if (!mounted) return;
          if (msg != null) {
            loadHistory(msg);
          } else {
            clearMsg(true);
          }
        });
        getApiConfigs().then((configs) {
          if (configs.isNotEmpty) {
            config = configs[0];
          } else {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) _showWelcomeScreen();
            });
          }
        });
        getHistorys().then((List<List<String>> results) async {
          final ids = await getEnabledStoryIds();
          if (!mounted) return;
          setState(() {
            currentStories = [
              for (final id in ids)
                for (final story in results)
                  if (story[1] == id) story
            ];
            historys = results;
            historys.sort((a, b) => int.parse(b[1]).compareTo(int.parse(a[1])));
          });
        });
        getStudents().then((List<List<String>> results) {
          setState(() {
            students = results;
            students.sort((a, b) => a[0].compareTo(b[0]));
          });
        });
        // 加载自动绘图和自动语音设置
        getAutoDraw().then((value) {
          setState(() {
            _isAutoDraw = value;
          });
        });
        getAutoVoice().then((value) {
          setState(() {
            _isAutoVoice = value;
          });
        });
        getAutoInspire().then((value) {
          setState(() {
            _isAutoInspire = value;
          });
        });
      }
    });
  }

  void _showWelcomeScreen() {
    Navigator.of(context).push(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (context) => StatefulBuilder(builder: (context, setState) {
          return Scaffold(
            body: Stack(
              children: [
                Container(
                  width: double.infinity,
                  height: double.infinity,
                  decoration: const BoxDecoration(
                    color: Color(0xfff2a0ac),
                  ),
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        I18n.t('welcome'),
                        style: const TextStyle(
                          fontSize: 28,
                          fontWeight: FontWeight.bold,
                          color: Colors.white,
                          shadows: [
                            Shadow(
                              offset: Offset(0, 2),
                              blurRadius: 4.0,
                              color: Color.fromARGB(64, 0, 0, 0),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 16),
                      Container(
                        padding: const EdgeInsets.all(20),
                        child: Image.asset(
                          "assets/moetalk.png",
                          width: 200,
                          height: 200,
                        ),
                      ),
                      const SizedBox(height: 16),
                      Text(
                        I18n.t('no_model_config'),
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          fontSize: 16,
                          color: Colors.white70,
                          height: 1.5,
                        ),
                      ),
                      const SizedBox(height: 60),
                      ElevatedButton(
                        onPressed: () {
                          Navigator.pop(context);
                          Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (context) => ConfigPage(
                                  updateFunc: updateConfig,
                                  currentConfig: config),
                            ),
                          );
                        },
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.white,
                          foregroundColor: const Color(0xfff2a0ac),
                          padding: const EdgeInsets.symmetric(
                              horizontal: 40, vertical: 16),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(30),
                          ),
                          elevation: 4,
                        ),
                        child: Text(
                          I18n.t('start_config'),
                          style: const TextStyle(
                              fontSize: 18, fontWeight: FontWeight.bold),
                        ),
                      ),
                    ],
                  ),
                ),
                Positioned(
                  top: 40,
                  right: 20,
                  child: IconButton(
                    icon: const Icon(Icons.language, color: Colors.white),
                    onPressed: () {
                      showDialog(
                          context: context,
                          builder: (context) {
                            return SimpleDialog(
                              title: Text(I18n.t('language')),
                              children: [
                                SimpleDialogOption(
                                  onPressed: () {
                                    setLanguage('zh');
                                    this.setState(() {
                                      I18n.locale = 'zh';
                                    });
                                    setState(() {});
                                    Navigator.pop(context);
                                  },
                                  child: const Text('中文'),
                                ),
                                SimpleDialogOption(
                                  onPressed: () {
                                    setLanguage('en');
                                    this.setState(() {
                                      I18n.locale = 'en';
                                    });
                                    setState(() {});
                                    Navigator.pop(context);
                                  },
                                  child: const Text('English'),
                                ),
                              ],
                            );
                          });
                    },
                  ),
                ),
              ],
            ),
          );
        }),
      ),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (state == AppLifecycleState.resumed) {
      isForeground = true;
      if (isAutoNotification) {
        isAutoNotification = false;
        notification.cancelAll();
      }
    } else {
      isForeground = false;
    }
  }

  @override
  void didChangeMetrics() {
    super.didChangeMetrics();
    final bottom = WidgetsBinding
        .instance.platformDispatcher.views.first.viewInsets.bottom;
    if (bottom > 10 && !keyboardOn) {
      debugPrint("keyboard on");
      keyboardOn = true;
      if (ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
    } else if (bottom < 10 && keyboardOn) {
      debugPrint("keyboard off");
      keyboardOn = false;
    }
  }

  void updateConfig(Config c) {
    setState(() {
      _invalidateConversation();
      config = c;
    });
    debugPrint("update config: ${c.toString()}");
  }

  void onMsgPressed(int index, LongPressStartDetails details) {
    HapticFeedback.heavyImpact();
    if (messages[index].type == Message.assistant) {
      assistantPopup(context, messages[index].message, details, studentName,
          (String edited) {
        debugPrint("edited: $edited");
        edited = edited.replaceAll("\n", "\\");
        if (edited == "DRAW") {
          getDraw(beforeIndex: index);
          return;
        }
        if (edited == "VOICE") {
          getVoice(messages[index].message);
          return;
        }
        if (edited == "FORMAT") {
          String msg = messages[index].message.replaceAll(":", "：");
          String var1 = "$studentName：", var2 = "$userName：";
          List<String> msgs = splitString(msg, [var1, var2]);
          debugPrint("msgs: $msgs");
          setState(() {
            _invalidateConversation();
            messages.removeAt(index);
            for (int i = 0; i < msgs.length; i++) {
              if (msgs[i].startsWith(var1)) {
                messages.insert(
                    index + i,
                    Message(
                        message: msgs[i].substring(var1.length),
                        type: Message.assistant));
              } else if (msgs[i].startsWith(var2)) {
                messages.insert(
                    index + i,
                    Message(
                        message: msgs[i]
                            .substring(var2.length)
                            .replaceAll("\\\\", "\\"),
                        type: Message.user));
              }
            }
          });
          return;
        }
        if (edited == "DELETE") {
          setState(() {
            _invalidateConversation();
            messages.removeRange(index, messages.length);
          });
          return;
        }
        setState(() {
          _invalidateConversation();
          messages[index].message = edited;
        });
      });
    } else if (messages[index].type == Message.user) {
      userPopup(context, messages[index].message, details,
          (String edited, bool isResend) {
        debugPrint("edited: $edited");
        if (edited == "DRAW") {
          getDraw(beforeIndex: index);
          return;
        }
        edited = edited.replaceAll("\n", "\\");
        if (edited.isEmpty) {
          setState(() {
            _invalidateConversation();
            messages.removeRange(index, messages.length);
          });
          return;
        }
        setState(() {
          _invalidateConversation();
          messages[index].message = edited;
        });
        if (mounted) {
          textController.clear();
          messages.removeRange(index + 1, messages.length);
          sendMsg(true);
        }
      });
    } else if (messages[index].type == Message.timestamp) {
      timePopup(context, int.parse(messages[index].message), details,
          (bool ifTransfer, DateTime? newTime) {
        if (ifTransfer) {
          setState(() {
            _invalidateConversation();
            messages[index].type = Message.system;
            messages[index].message =
                timestampToSystemMsg(messages[index].message);
          });
        } else {
          debugPrint(newTime.toString());
          setState(() {
            _invalidateConversation();
            messages[index].message =
                newTime!.millisecondsSinceEpoch.toString();
          });
        }
      });
    } else if (messages[index].type == Message.system) {
      systemPopup(context, messages[index].message,
          (String edited, bool isSend) {
        debugPrint("edited: $edited");
        if (edited == "DRAW") {
          getDraw(beforeIndex: index);
          return;
        }
        if (edited.isEmpty) {
          setState(() {
            _invalidateConversation();
            messages.removeAt(index);
          });
        } else {
          setState(() {
            _invalidateConversation();
            messages[index].message = edited;
          });
          if (isSend) {
            messages.removeRange(index + 1, messages.length);
            sendMsg(true, forceSend: true);
          }
        }
      });
    } else if (messages[index].type == Message.image) {
      imagePopup(context, details, (int edited) {
        if (edited == 0) {
          setState(() {
            _useBackground(messages[index].message);
          });
        }
        if (edited == 2) {
          openMediaReference(messages[index].message);
        }
        if (edited == 1) {
          setState(() {
            _invalidateConversation();
            messages.removeAt(index);
          });
          unawaited(_saveTempHistory());
        }
      });
    }
  }

  void loadHistory(String msg) {
    List<Message> msgs = jsonToMsg(msg);
    setState(() {
      _invalidateConversation();
      messages
        ..clear()
        ..addAll(msgs);
      _voiceCache.clear();
      _voiceRequests.clear();
      _singleViewIndex = 0;
      _isListViewMode = false;
      final images = messages.where((m) => m.type == Message.image);
      _useBackground(images.isEmpty ? avatar : images.last.message,
          isAvatar: images.isEmpty);
    });
    unawaited(_saveTempHistory());
  }

  void updateResponse(String response) {
    setState(() {
      response =
          response.replaceAll(RegExp(r'[\\]+'), r'\'); // make all \\ count as 1
      for (var m in response.split("\\")) {
        if (m.isEmpty) continue;
        debugPrint("response chunk: $m");
        messages.add(Message(message: m, type: Message.assistant));
      }
      _conversationVersion++;
    });
  }

  Future<void> clearMsg(bool clear) async {
    late final int version;
    setState(() {
      _invalidateConversation();
      version = _conversationVersion;
      if (clear) messages.clear();
      _voiceCache.clear();
      _voiceRequests.clear();
    });

    final values = await Future.wait<String>([
      getUserName(),
      getStudentName(),
      getAvatar(),
      getOriginalMsg(),
    ]);
    if (!_isCurrentConversation(version)) return;

    setState(() {
      userName = values[0];
      studentName = values[1];
      avatar = values[2];
      _useBackground(avatar, isAvatar: true);
      if (clear) {
        final originalMsg = values[3];
        for (var m in originalMsg.split("\\")) {
          messages.add(Message(message: m, type: Message.assistant));
        }
        _conversationVersion++;
        _singleViewIndex = 0;
      }
    });
    await _saveTempHistory();
  }

  void logMsg(List<List<String>> msg) {
    for (var m in msg) {
      debugPrint("${m[0]}: ${m[1]}");
    }
    debugPrint("model: ${config.model}");
  }

  void _showCompletionAlert({
    required String title,
    required String message,
  }) {
    if (!mounted) return;
    if (isForeground) {
      snackBarAlert(context, message, queue: true);
    } else {
      unawaited(notification.showNotification(
        title: title,
        body: message,
        showAvator: false,
      ));
    }
  }

  Future<void> sendMsg(bool realSend, {bool forceSend = false}) async {
    if (inputLock) {
      return;
    }
    if (!forceSend) {
      if ((!realSend) || (realSend && textController.text.isNotEmpty)) {
        setState(() {
          _invalidateConversation();
          if (messages.isNotEmpty && messages.last.type == Message.user) {
            userMsg = "$userMsg\\${textController.text}";
            messages.last.message = userMsg;
          } else {
            userMsg = textController.text;
            messages.add(Message(message: userMsg, type: Message.user));
          }
          textController.clear();
        });
        debugPrint(userMsg);
        setState(() {
          _singleViewIndex = messages.isNotEmpty ? messages.length - 1 : 0;
        });
        if (!realSend) {
          unawaited(_saveTempHistory());
          return;
        }
      }
      userMsg = "";
    }
    late final int requestEpoch;
    late final int operation;
    setState(() {
      inputLock = true;
      operation = ++_replyOperation;
      requestEpoch = _conversationEpoch;
      debugPrint("inputLocked");
    });
    final requestMessages = _copyMessages(messages);

    if (_isAutoDraw) {
      unawaited(getDraw(sourceMessages: requestMessages));
    }

    void unlockInput() {
      if (mounted && operation == _replyOperation && inputLock) {
        setState(() => inputLock = false);
        debugPrint("inputUnlocked");
      }
    }

    try {
      final msg = await parseMsg(requestMessages, storyContext,
          [Message(message: await getEndPrompt(), type: Message.system)]);
      if (!_isCurrentConversationEpoch(requestEpoch) ||
          operation != _replyOperation) {
        return;
      }
      logMsg(msg);
      String response = await collectCompletion(config, msg);
      if (!_isCurrentConversationEpoch(requestEpoch) ||
          operation != _replyOperation) {
        return;
      }
      response = response.replaceAll(RegExp(r'[\n\\]+'), r'\');
      response = randomizeBackslashes(response);
      response = response.replaceAll(RegExp(await getResponseRegex()), '');
      if (!_isCurrentConversationEpoch(requestEpoch) ||
          operation != _replyOperation) {
        return;
      }

      updateResponse(response);
      debugPrint("done.");
      await _saveTempHistory();
      unlockInput();
      if (_isCurrentConversationEpoch(requestEpoch) &&
          operation == _replyOperation) {
        _showCompletionAlert(
          title: I18n.t('chat'),
          message: I18n.t('reply_completed'),
        );
      }
    } catch (e) {
      debugPrint(e.toString());
      if (_isCurrentConversationEpoch(requestEpoch) &&
          operation == _replyOperation) {
        snackBarAlert(context, e.toString());
      }
    } finally {
      unlockInput();
    }
  }

  Future<void> getVoice(String text) async {
    if (text.isEmpty) {
      snackBarAlert(context, I18n.t('msg_empty'));
      return;
    }

    final operation = ++_voiceOperation;
    final conversationVersion = _conversationVersion;

    if (_voiceCache.containsKey(text)) {
      try {
        if (operation == _voiceOperation) {
          await playAudio(context, _voiceCache[text]!);
        }
        return;
      } catch (e) {
        _voiceCache.remove(text);
      }
    }

    var request = _voiceRequests[text];
    if (request == null) {
      request = getAudio(context, text);
      _voiceRequests[text] = request;
    }

    try {
      final path = await request;
      if (path != null &&
          path.isNotEmpty &&
          _isCurrentConversation(conversationVersion)) {
        _voiceCache[text] = path;
      }
      if (path != null &&
          path.isNotEmpty &&
          operation == _voiceOperation &&
          _isCurrentConversation(conversationVersion)) {
        await playAudio(context, path);
      }
    } catch (e) {
      if (!context.mounted) return;
      snackBarAlert(context, "${I18n.t('voice_gen_failed')}: $e");
    } finally {
      if (identical(_voiceRequests[text], request)) {
        _voiceRequests.remove(text);
      }
    }
  }

  Future<void> getMsg() async {
    if (_isInspiring) return;
    final operation = ++_inspireOperation;
    final conversationVersion = _conversationVersion;
    setState(() => _isInspiring = true);
    Route<dynamic>? progressRoute;
    try {
      final requestMessages = _copyMessages(messages);
      final msg = await parseMsg(
        requestMessages,
        storyContext,
        [Message(message: await getInspirePrompt(), type: Message.system)],
      );
      if (!_isCurrentConversation(conversationVersion) ||
          operation != _inspireOperation) {
        return;
      }

      logMsg(msg);
      progressRoute = await _showProgressDialog(I18n.t('gen_candidate_resp'));
      final result = await collectCompletion(config, msg);
      _closeDialogRoute(progressRoute);
      progressRoute = null;
      if (!_isCurrentConversation(conversationVersion) ||
          operation != _inspireOperation) {
        return;
      }

      final responseRegex = RegExp(await getResponseRegex());
      List<String> candidates = result
          .replaceAll(responseRegex, '')
          .split('||')
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList();
      if (candidates.isEmpty) {
        final fallback = result.replaceAll(responseRegex, '').trim();
        if (fallback.isNotEmpty) {
          candidates = [fallback];
        }
      }
      if (candidates.isEmpty) {
        throw Exception(I18n.t('msg_empty'));
      }

      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(I18n.t('select_reply')),
          content: SizedBox(
            width: double.maxFinite,
            child: ListView.builder(
              shrinkWrap: true,
              itemCount: candidates.length,
              itemBuilder: (context, index) => Card(
                child: ListTile(
                  title: Text(
                    '${I18n.t('option')} ${index + 1}',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  subtitle: Text(candidates[index]),
                  onTap: () {
                    if (_isCurrentConversation(conversationVersion)) {
                      textController.text = candidates[index];
                    }
                    Navigator.of(dialogContext).pop();
                    if (_isCurrentConversation(conversationVersion)) {
                      sendMsg(true);
                    }
                  },
                  onLongPress: () {
                    if (_isCurrentConversation(conversationVersion)) {
                      textController.text = candidates[index];
                      FocusScope.of(context).requestFocus(fn);
                    }
                    Navigator.of(dialogContext).pop();
                  },
                ),
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: Text(I18n.t('cancel')),
            ),
            TextButton(
              onPressed: () {
                Navigator.of(dialogContext).pop();
                if (_isCurrentConversation(conversationVersion)) {
                  _isInspiring = false;
                  getMsg();
                }
              },
              child: Text(I18n.t('regenerate')),
            ),
          ],
        ),
      );
    } catch (e) {
      if (_isCurrentConversation(conversationVersion) &&
          operation == _inspireOperation) {
        snackBarAlert(context, e.toString());
      }
    } finally {
      _closeDialogRoute(progressRoute);
      if (mounted && operation == _inspireOperation) {
        setState(() => _isInspiring = false);
      }
    }
  }

  Future<void> getWelcomeMsg() async {
    if (_isWelcoming) return;
    final operation = ++_welcomeOperation;
    final conversationVersion = _conversationVersion;
    setState(() => _isWelcoming = true);
    Route<dynamic>? progressRoute;

    // 获取当前日期和时间
    final now = DateTime.now();
    final dateStr = '${now.year}年${now.month}月${now.day}日';
    final timeStr =
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';

    try {
      // 获取欢迎语提示词并替换变量
      String welcomePrompt = await getWelcomePrompt();
      welcomePrompt = welcomePrompt
          .replaceAll('{{date}}', dateStr)
          .replaceAll('{{time}}', timeStr);
      final msg = await parseMsg(
        const <Message>[],
        storyContext,
        [Message(message: welcomePrompt, type: Message.system)],
      );
      if (!_isCurrentConversation(conversationVersion) ||
          operation != _welcomeOperation) {
        return;
      }
      logMsg(msg);

      progressRoute = await _showProgressDialog(I18n.t('gen_candidate_resp'));
      final result = await collectCompletion(config, msg);
      _closeDialogRoute(progressRoute);
      progressRoute = null;
      if (!_isCurrentConversation(conversationVersion) ||
          operation != _welcomeOperation) {
        return;
      }

      final responseRegex = RegExp(await getResponseRegex());
      List<String> candidates = result
          .replaceAll(responseRegex, '')
          .split('||')
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList();
      if (candidates.isEmpty) {
        final fallback = result.replaceAll(responseRegex, '').trim();
        if (fallback.isNotEmpty) candidates = [fallback];
      }

      await showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text(I18n.t('welcome')),
          content: SizedBox(
            width: double.maxFinite,
            child: ListView.builder(
              shrinkWrap: true,
              itemCount: candidates.length,
              itemBuilder: (context, index) => Card(
                child: ListTile(
                  title: Text(
                    '${I18n.t('option')} ${index + 1}',
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  subtitle: Text(candidates[index]),
                  onTap: () {
                    Navigator.of(dialogContext).pop();
                    if (!_isCurrentConversation(conversationVersion)) return;
                    setState(() {
                      _invalidateConversation();
                      messages.clear();
                      _voiceCache.clear();
                      _voiceRequests.clear();
                      for (final part in candidates[index].split("\\")) {
                        if (part.isNotEmpty) {
                          messages.add(Message(
                            message: part,
                            type: Message.assistant,
                          ));
                        }
                      }
                      _conversationVersion++;
                      _singleViewIndex = 0;
                    });
                    unawaited(_saveTempHistory());
                  },
                ),
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: Text(I18n.t('cancel')),
            ),
            TextButton(
              onPressed: () {
                Navigator.of(dialogContext).pop();
                if (_isCurrentConversation(conversationVersion)) {
                  _isWelcoming = false;
                  getWelcomeMsg();
                }
              },
              child: Text(I18n.t('regenerate')),
            ),
          ],
        ),
      );
    } catch (e) {
      if (_isCurrentConversation(conversationVersion) &&
          operation == _welcomeOperation) {
        snackBarAlert(context, e.toString());
      }
    } finally {
      _closeDialogRoute(progressRoute);
      if (mounted && operation == _welcomeOperation) {
        setState(() => _isWelcoming = false);
      }
    }
  }

  Future<void> getDraw({
    int? beforeIndex,
    List<Message>? sourceMessages,
  }) async {
    if (_isDrawing) return;
    final operation = ++_drawOperation;
    final conversationEpoch = _conversationEpoch;
    setState(() => _isDrawing = true);
    try {
      await _runDraw(
        beforeIndex: beforeIndex,
        sourceMessages: sourceMessages,
        conversationEpoch: conversationEpoch,
        operation: operation,
      );
    } catch (error) {
      if (_isCurrentConversationEpoch(conversationEpoch) &&
          operation == _drawOperation) {
        snackBarAlert(context, "${I18n.t('error')} $error");
      }
    } finally {
      if (mounted && operation == _drawOperation) {
        setState(() => _isDrawing = false);
      }
    }
  }

  Future<void> _runDraw({
    int? beforeIndex,
    List<Message>? sourceMessages,
    required int conversationEpoch,
    required int operation,
  }) async {
    final List<Message> drawMessages = sourceMessages != null
        ? _copyMessages(sourceMessages)
        : beforeIndex == null
            ? _copyMessages(messages)
            : _copyMessages(messages.take(beforeIndex));
    List<List<String>> msg = await parseMsg(drawMessages, storyContext,
        [Message(message: await getDrawPrompt(), type: Message.system)]);
    if (!_isCurrentConversationEpoch(conversationEpoch) ||
        operation != _drawOperation) {
      return;
    }
    // If auto-draw mode enabled, do not show dialog — generate prompt and image directly with retries.
    if (_isAutoDraw) {
      if (!mounted) return;
      snackBarAlert(context, I18n.t('generating'));
      final SdConfig sdConfig = await getSdConfig();
      const int maxRetries = 4;
      final String responseRegex = await getResponseRegex();

      // Generate prompt using the aidraw LLM (same as AiDraw.buildPrompt)
      String promptText = '';
      bool promptOk = false;
      String lastPromptError = '';
      for (int attempt = 1; attempt <= maxRetries; attempt++) {
        if (!_isCurrentConversationEpoch(conversationEpoch) ||
            operation != _drawOperation) {
          return;
        }
        try {
          final Completer<String> promptCompleter = Completer<String>();
          String result = '';
          final Config? aidrawCfg = await getAidrawApiConfig();
          final Config configToUse = aidrawCfg ?? config;
          completion(configToUse, msg, (String data) {
            result += data.replaceAll("\n", " ");
          }, () {
            final cand = result
                .split('||')
                .last
                .replaceAll(RegExp(responseRegex), '')
                .trim();
            if (!promptCompleter.isCompleted) {
              promptCompleter.complete(cand);
            }
          }, (String error) {
            lastPromptError = error;
            if (!promptCompleter.isCompleted) {
              promptCompleter.completeError(error);
            }
          });
          final String cand = await promptCompleter.future.timeout(
            const Duration(minutes: 2),
            onTimeout: () {
              lastPromptError = 'timeout';
              return '';
            },
          );
          if (cand.isNotEmpty) {
            promptText = cand;
            promptOk = true;
            break;
          } else if (lastPromptError.isEmpty) {
            lastPromptError = 'empty response';
          }
        } catch (e) {
          lastPromptError = e.toString();
          debugPrint('prompt generation attempt $attempt failed: $e');
        }
      }

      if (!promptOk) {
        if (mounted) {
          snackBarAlert(
              context, "${I18n.t('draw_prompt_failed')}: $lastPromptError");
        }
        return;
      }
      if (!_isCurrentConversationEpoch(conversationEpoch) ||
          operation != _drawOperation) {
        return;
      }

      // Try generating image with retries
      String? finalUrl;
      bool genOk = false;
      for (int attempt = 1; attempt <= maxRetries; attempt++) {
        if (!_isCurrentConversationEpoch(conversationEpoch) ||
            operation != _drawOperation) {
          return;
        }
        try {
          finalUrl = await generateImageTask(
            promptText: promptText,
            sdConfig: sdConfig,
          );
          if (finalUrl != null) {
            genOk = true;
            break;
          }
        } catch (e) {
          debugPrint('image generation attempt $attempt failed: $e');
        }
      }

      if (!genOk || finalUrl == null) {
        if (mounted) snackBarAlert(context, I18n.t('draw_failed_try_again'));
        return;
      }

      if (_isCurrentConversationEpoch(conversationEpoch) &&
          operation == _drawOperation) {
        final String finalUrlNonNull = finalUrl;
        setState(() {
          _useBackground(finalUrlNonNull);
          messages.add(Message(message: finalUrlNonNull, type: Message.image));
          _conversationVersion++;
        });
        await _saveTempHistory();
        if (_isCurrentConversationEpoch(conversationEpoch) &&
            operation == _drawOperation) {
          _showCompletionAlert(
            title: I18n.t('drawing_config'),
            message: I18n.t('draw_completed'),
          );
        }
      }
      return;
    }

    var result = await showDialog(
        context: context,
        barrierDismissible: false,
        builder: (context) => AiDraw(msg: msg, config: config));

    if (!_isCurrentConversationEpoch(conversationEpoch) ||
        operation != _drawOperation) {
      return;
    }

    if (result is Map &&
        (result['action'] == 'start' || result['action'] == 'redraw')) {
      String prompt = result['prompt'];
      SdConfig sdConfig = result['sdConfig'];

      snackBarAlert(context, I18n.t('generating'));

      try {
        String? finalUrl = await generateImageTask(
          promptText: prompt,
          sdConfig: sdConfig,
        );

        if (finalUrl != null &&
            _isCurrentConversationEpoch(conversationEpoch) &&
            operation == _drawOperation) {
          if (!isForeground) {
            notification.showNotification(
                title: '绘画', body: '绘画完成！', showAvator: false);
          }

          var previewResult = await showDialog(
              context: context,
              barrierDismissible: false,
              builder: (context) => AiDraw(
                  msg: null,
                  config: config,
                  initialImageUrl: finalUrl,
                  promptForRedraw: prompt));

          if (!_isCurrentConversationEpoch(conversationEpoch) ||
              operation != _drawOperation) {
            return;
          }
          if (previewResult is String) {
            setState(() {
              _useBackground(previewResult);
              messages
                  .add(Message(message: previewResult, type: Message.image));
              _conversationVersion++;
            });
            await _saveTempHistory();
          } else if (previewResult is Map &&
              previewResult['action'] == 'redraw') {
            // Recursively call getDraw if they want to redraw from preview
            // We simulate the dialog returning 'redraw' again by calling a helper or simply passing it back to a loop.
            // A simpler way: just show snackbar and call a handler.
            await handleRedraw(
              previewResult['prompt'],
              previewResult['sdConfig'],
              conversationEpoch: conversationEpoch,
              operation: operation,
            );
          }
        }
      } catch (e) {
        if (mounted) snackBarAlert(context, "${I18n.t('error')} $e");
      }
    } else if (result is String &&
        _isCurrentConversationEpoch(conversationEpoch) &&
        operation == _drawOperation) {
      setState(() {
        _useBackground(result);
        messages.add(Message(message: result, type: Message.image));
        _conversationVersion++;
      });
      await _saveTempHistory();
    }
  }

  Future<void> handleRedraw(
    String prompt,
    SdConfig sdConfig, {
    required int conversationEpoch,
    required int operation,
  }) async {
    snackBarAlert(context, I18n.t('generating'));
    try {
      String? finalUrl = await generateImageTask(
        promptText: prompt,
        sdConfig: sdConfig,
      );
      if (finalUrl != null &&
          _isCurrentConversationEpoch(conversationEpoch) &&
          operation == _drawOperation) {
        if (!isForeground) {
          notification.showNotification(
              title: '绘画', body: '绘画完成！', showAvator: false);
        }
        var previewResult = await showDialog(
            context: context,
            barrierDismissible: false,
            builder: (context) => AiDraw(
                msg: null,
                config: config,
                initialImageUrl: finalUrl,
                promptForRedraw: prompt));
        if (!_isCurrentConversationEpoch(conversationEpoch) ||
            operation != _drawOperation) {
          return;
        }
        if (previewResult is String) {
          setState(() {
            _useBackground(previewResult);
            messages.add(Message(message: previewResult, type: Message.image));
            _conversationVersion++;
          });
          await _saveTempHistory();
        } else if (previewResult is Map &&
            previewResult['action'] == 'redraw') {
          await handleRedraw(
            previewResult['prompt'],
            previewResult['sdConfig'],
            conversationEpoch: conversationEpoch,
            operation: operation,
          );
        }
      }
    } catch (e) {
      if (mounted) snackBarAlert(context, "${I18n.t('error')} $e");
    }
  }

  void _showDisplaySettings() {
    double fontSize = displaySettings.fontSize;
    String textColorHex = displaySettings.textColorHex;
    String nameColorHex = displaySettings.nameColorHex;
    bool textOutline = displaySettings.textOutline;
    double outlineWidth = displaySettings.outlineWidth;
    String outlineColorHex = displaySettings.outlineColorHex;

    final TextEditingController textColorCtrl =
        TextEditingController(text: textColorHex);
    final TextEditingController nameColorCtrl =
        TextEditingController(text: nameColorHex);
    final TextEditingController outlineColorCtrl =
        TextEditingController(text: outlineColorHex);

    showDialog(
      context: context,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            return AlertDialog(
              title: Text(I18n.t('display_settings')),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // ===== 字体大小 =====
                    Text(I18n.t('font_size'),
                        style: const TextStyle(fontWeight: FontWeight.bold)),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        IconButton(
                          icon: const Icon(Icons.remove_circle_outline),
                          onPressed: () => fontSize > 10
                              ? setDialogState(() => fontSize -= 1)
                              : null,
                        ),
                        Expanded(
                          child: Slider(
                            value: fontSize,
                            min: 10,
                            max: 48,
                            divisions: 38,
                            label: '${fontSize.round()}',
                            onChanged: (v) => setDialogState(
                                () => fontSize = v.roundToDouble()),
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.add_circle_outline),
                          onPressed: () => fontSize < 48
                              ? setDialogState(() => fontSize += 1)
                              : null,
                        ),
                      ],
                    ),
                    Center(
                        child: Text('${fontSize.round()}px',
                            style: TextStyle(
                                fontSize: fontSize.clamp(12.0, 48.0)))),
                    const SizedBox(height: 16),

                    // ===== 消息文字颜色 =====
                    Text(I18n.t('text_color'),
                        style: const TextStyle(fontWeight: FontWeight.bold)),
                    const SizedBox(height: 8),
                    _colorRow(ctx, setDialogState, textColorCtrl, textColorHex),
                    const SizedBox(height: 8),
                    TextField(
                      controller: textColorCtrl,
                      decoration: InputDecoration(
                        labelText: '${I18n.t('text_color')} Hex',
                        hintText: 'FFDDDD',
                        border: const OutlineInputBorder(),
                        isCollapsed: true,
                        contentPadding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 12),
                      ),
                    ),
                    const SizedBox(height: 16),

                    // ===== 名字文字颜色 =====
                    Text(I18n.t('name_color'),
                        style: const TextStyle(fontWeight: FontWeight.bold)),
                    const SizedBox(height: 8),
                    _colorRow(ctx, setDialogState, nameColorCtrl, nameColorHex),
                    const SizedBox(height: 8),
                    TextField(
                      controller: nameColorCtrl,
                      decoration: InputDecoration(
                        labelText: '${I18n.t('name_color')} Hex',
                        hintText: 'FFCCCC',
                        border: const OutlineInputBorder(),
                        isCollapsed: true,
                        contentPadding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 12),
                      ),
                    ),
                    const SizedBox(height: 16),

                    // ===== 描边开关 =====
                    Row(
                      children: [
                        Text(I18n.t('text_outline'),
                            style:
                                const TextStyle(fontWeight: FontWeight.bold)),
                        const Spacer(),
                        Switch(
                          value: textOutline,
                          onChanged: (v) =>
                              setDialogState(() => textOutline = v),
                        ),
                      ],
                    ),
                    if (textOutline) ...[
                      const SizedBox(height: 4),
                      Text(I18n.t('outline_width'),
                          style: const TextStyle(fontWeight: FontWeight.bold)),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          IconButton(
                            icon: const Icon(Icons.remove_circle_outline),
                            onPressed: () => outlineWidth > 0.5
                                ? setDialogState(() => outlineWidth -= 0.5)
                                : null,
                          ),
                          Expanded(
                            child: Slider(
                              value: outlineWidth,
                              min: 0.5,
                              max: 6.0,
                              divisions: 11,
                              label: outlineWidth.toStringAsFixed(1),
                              onChanged: (v) => setDialogState(() =>
                                  outlineWidth =
                                      double.parse(v.toStringAsFixed(1))),
                            ),
                          ),
                          IconButton(
                            icon: const Icon(Icons.add_circle_outline),
                            onPressed: () => outlineWidth < 6.0
                                ? setDialogState(() => outlineWidth += 0.5)
                                : null,
                          ),
                        ],
                      ),
                      Center(
                          child: Text('${outlineWidth.toStringAsFixed(1)}px')),
                      const SizedBox(height: 12),

                      // ===== 描边颜色 =====
                      Text(I18n.t('outline_color'),
                          style: const TextStyle(fontWeight: FontWeight.bold)),
                      const SizedBox(height: 8),
                      _colorRow(ctx, setDialogState, outlineColorCtrl,
                          outlineColorHex),
                      const SizedBox(height: 8),
                      TextField(
                        controller: outlineColorCtrl,
                        decoration: InputDecoration(
                          labelText: '${I18n.t('outline_color')} Hex',
                          hintText: '666666',
                          border: const OutlineInputBorder(),
                          isCollapsed: true,
                          contentPadding: const EdgeInsets.symmetric(
                              horizontal: 10, vertical: 12),
                        ),
                      ),
                      const SizedBox(height: 12),
                    ],
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: Text(I18n.t('cancel')),
                ),
                TextButton(
                  onPressed: () async {
                    final textColor = textColorCtrl.text.trim();
                    final nameColor = nameColorCtrl.text.trim();
                    final outlineColor = outlineColorCtrl.text.trim();
                    await Future.wait<void>([
                      setDisplayFontSize(fontSize),
                      setDisplayTextColor(textColor),
                      setDisplayNameColor(nameColor),
                      setDisplayTextOutline(textOutline),
                      setDisplayOutlineWidth(outlineWidth),
                      setDisplayOutlineColor(outlineColor),
                    ]);
                    if (!mounted || !ctx.mounted) return;
                    displaySettings.fontSize = fontSize;
                    displaySettings.textColorHex = textColor;
                    displaySettings.nameColorHex = nameColor;
                    displaySettings.textOutline = textOutline;
                    displaySettings.outlineWidth = outlineWidth;
                    displaySettings.outlineColorHex = outlineColor;
                    displaySettingsVersion.value++;
                    setState(() => _displaySettingsKey++);
                    Navigator.pop(ctx);
                  },
                  child: Text(I18n.t('confirm')),
                ),
              ],
            );
          },
        );
      },
    );
  }

  Widget _colorRow(BuildContext ctx, StateSetter setDialogState,
      TextEditingController controller, String currentHex) {
    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: [
        _colorChip2(ctx, setDialogState, controller, '', I18n.t('auto')),
        _colorChip2(ctx, setDialogState, controller, 'FFFFFF', I18n.t('white')),
        _colorChip2(ctx, setDialogState, controller, '000000', I18n.t('black')),
        _colorChip2(ctx, setDialogState, controller, 'FF4444', I18n.t('red')),
        _colorChip2(ctx, setDialogState, controller, '44AAFF', I18n.t('blue')),
        _colorChip2(ctx, setDialogState, controller, 'FFD700', I18n.t('gold')),
        _colorChip2(ctx, setDialogState, controller, 'FF69B4', I18n.t('pink')),
      ],
    );
  }

  Widget _colorChip2(BuildContext ctx, StateSetter setDialogState,
      TextEditingController controller, String hex, String label) {
    return GestureDetector(
      onTap: () => setDialogState(() => controller.text = hex),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: hex.isEmpty
              ? Colors.grey.shade300
              : Color(int.parse('FF$hex', radix: 16)),
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
              color:
                  controller.text == hex ? Colors.blue : Colors.grey.shade400,
              width: controller.text == hex ? 2 : 1),
        ),
        child: Text(
          label,
          style: TextStyle(
            color:
                hex.isEmpty || hex == 'FFFFFF' ? Colors.black87 : Colors.white,
            fontWeight:
                controller.text == hex ? FontWeight.bold : FontWeight.normal,
          ),
        ),
      ),
    );
  }

  void _showStatusDialog() {
    // 编辑器
    final controller = TextEditingController(text: _characterStatus);
    // 显示状态信息对话框
    showDialog(
      context: context,
      builder: (BuildContext context) {
        return AlertDialog(
          title: Text('$studentName${I18n.t('status_suffix')}'),
          content: SingleChildScrollView(
            child: MarkdownBody(
              data: _characterStatus!,
            ),
          ),
          actions: [
            // 编辑按钮
            TextButton(
              onPressed: () {
                Navigator.of(context).pop();
                showDialog(
                  context: context,
                  builder: (context) => AlertDialog(
                    title: Text(I18n.t('edit_status')),
                    content: TextField(
                      maxLines: null,
                      minLines: 1,
                      controller: controller,
                    ),
                    actions: [
                      TextButton(
                        onPressed: () {
                          controller.clear();
                        },
                        child: Text(I18n.t('clear')),
                      ),
                      TextButton(
                        onPressed: () {
                          if (controller.text.isNotEmpty) {
                            setState(() {
                              _characterStatus = controller.text;
                              _statusConversationVersion = _conversationVersion;
                            });
                          }
                          Navigator.of(context).pop();
                          _showStatusDialog();
                        },
                        child: Text(I18n.t('confirm')),
                      ),
                    ],
                  ),
                );
              },
              child: Text(I18n.t('edit')),
            ),
            // 重新查询
            TextButton(
              onPressed: () {
                Navigator.of(context).pop();
                getStatus(forceGet: true);
              },
              child: Text(I18n.t('refresh')),
            ),
            // 添加到对话
            TextButton(
              onPressed: () {
                final status = _characterStatus!;
                Navigator.of(context).pop();
                setState(() {
                  _invalidateConversation();
                  messages.add(Message(message: status, type: Message.system));
                  _conversationVersion++;
                  _singleViewIndex = messages.length - 1;
                });
                unawaited(_saveTempHistory());
              },
              child: Text(I18n.t('add_to_chat')),
            ),
          ],
        );
      },
    );
  }

  Future<void> getStatus({bool forceGet = false}) async {
    final needsFetch = forceGet ||
        _characterStatus == null ||
        _characterStatus == I18n.t("no_status") ||
        _statusConversationVersion != _conversationVersion;
    if (!needsFetch) {
      _showStatusDialog();
      return;
    }
    if (_isGettingStatus) return;

    final operation = ++_statusOperation;
    final conversationVersion = _conversationVersion;
    setState(() => _isGettingStatus = true);
    Route<dynamic>? progressRoute;
    try {
      final msg = await parseMsg(
        _copyMessages(messages),
        storyContext,
        [Message(message: await getStatusPrompt(), type: Message.system)],
      );
      if (!_isCurrentConversation(conversationVersion) ||
          operation != _statusOperation) {
        return;
      }
      logMsg(msg);

      progressRoute = await _showProgressDialog(I18n.t('analyzing_status'));
      final result = await collectCompletion(config, msg);
      _closeDialogRoute(progressRoute);
      progressRoute = null;
      if (!_isCurrentConversation(conversationVersion) ||
          operation != _statusOperation) {
        return;
      }

      final cleanResult =
          result.replaceAll(RegExp(await getResponseRegex()), '').trim();
      if (cleanResult.isNotEmpty &&
          _isCurrentConversation(conversationVersion) &&
          operation == _statusOperation) {
        setState(() {
          _characterStatus = cleanResult;
          _statusConversationVersion = conversationVersion;
        });
      }
      if (_isCurrentConversation(conversationVersion)) {
        _showStatusDialog();
      }
    } catch (e) {
      if (_isCurrentConversation(conversationVersion) &&
          operation == _statusOperation) {
        snackBarAlert(context, "${I18n.t('get_status_failed')}: $e");
      }
    } finally {
      _closeDialogRoute(progressRoute);
      if (mounted && operation == _statusOperation) {
        setState(() => _isGettingStatus = false);
      }
    }
  }

  Widget _buildChatPage() {
    return Scaffold(
      key: ValueKey(_displaySettingsKey),
      appBar: _isFullScreen
          ? null // Hide the AppBar in fullscreen mode
          : AppBar(
              title: const SizedBox(
                  height: 22,
                  child: Image(
                      image: AssetImage("assets/moetalk.png"),
                      fit: BoxFit.fitHeight)),
              flexibleSpace: Container(
                decoration: const BoxDecoration(
                  color: Color(0xfff2a0ac),
                ),
              ),
              actions: <Widget>[
                // Status
                IconButton(
                  icon: const Icon(Icons.monitor_heart),
                  color: Colors.white,
                  onPressed: () {
                    getStatus();
                  },
                ),
                // Reset
                IconButton(
                  icon: const Icon(Icons.refresh),
                  color: Colors.white,
                  onPressed: () {
                    clearMsg(true);
                    snackBarAlert(context, I18n.t('reset'));
                  },
                  onLongPress: () {
                    getWelcomeMsg();
                  },
                ),
                // Edit
                IconButton(
                    icon: const Icon(Icons.edit),
                    color: Colors.white,
                    onPressed: () {
                      Navigator.push(
                          context,
                          MaterialPageRoute(
                              builder: (context) =>
                                  MsgEditor(msgs: messages))).then((msgs) {
                        if (!mounted) return;
                        setState(_invalidateConversation);
                        unawaited(_saveTempHistory());
                      });
                    }),
                // Save
                IconButton(
                  icon: const Icon(Icons.save),
                  color: Colors.white,
                  onPressed: () async {
                    if (!context.mounted) return;
                    String? value = await namingHistory(
                        context,
                        "",
                        config,
                        await parseMsg(messages, storyContext, [
                          Message(
                              message: await getSummaryPrompt(),
                              type: Message.system)
                        ]));
                    if (value != null) {
                      debugPrint(value);
                      addHistory(msgListToJson(messages), value);
                      if (!context.mounted) return;
                      snackBarAlert(context, I18n.t('saved'));
                      getHistorys().then((List<List<String>> results) {
                        setState(() {
                          historys = results;
                          historys.sort((a, b) =>
                              int.parse(b[1]).compareTo(int.parse(a[1])));
                        });
                      });
                    } else {
                      debugPrint("cancel");
                    }
                  },
                ),
              ],
            ),
      body: Container(
        decoration: BoxDecoration(image: backgroundImage),
        child: GestureDetector(
          key: const ValueKey('chat-background-gesture'),
          behavior: HitTestBehavior.opaque,
          onHorizontalDragStart: (_) => _backgroundDragDistance = 0,
          onHorizontalDragUpdate: (details) =>
              _backgroundDragDistance += details.delta.dx,
          onHorizontalDragEnd: (details) {
            if (_backgroundDragDistance.abs() >= 48 ||
                details.velocity.pixelsPerSecond.dx.abs() >= 300) {
              _cycleBackground((_backgroundDragDistance == 0
                          ? details.velocity.pixelsPerSecond.dx
                          : _backgroundDragDistance) <
                      0
                  ? 1
                  : -1);
            }
          },
          onTap: () {
            fn.unfocus();
            setState(() {
              _isToolsExpanded = false;
            });
          },
          child: Column(
            children: [
              Expanded(
                child: _isListViewMode
                    ? Container(
                        color: Colors.black.withOpacity(0.3),
                        child: Builder(builder: (context) {
                          // Scroll to bottom only once when the widget builds
                          SchedulerBinding.instance.addPostFrameCallback((_) {
                            if (scrollController.hasClients) {
                              scrollController.animateTo(
                                scrollController.position.maxScrollExtent *
                                    _singleViewIndex /
                                    (messages.isEmpty ? 1 : messages.length),
                                duration: const Duration(milliseconds: 300),
                                curve: Curves.easeOut,
                              );
                            }
                          });

                          return ListView.builder(
                            padding: const EdgeInsets.symmetric(vertical: 8.0),
                            controller: scrollController,
                            itemCount: messages.length,
                            itemBuilder: (context, index) {
                              final message = messages[index];
                              return GestureDetector(
                                onTap: () {
                                  setState(() {
                                    _isListViewMode = false;
                                    _singleViewIndex = index;
                                    if (messages[_singleViewIndex].type ==
                                        Message.image) {
                                      // change background
                                      _useBackground(
                                          messages[_singleViewIndex].message);
                                      // skip image
                                      _singleViewIndex =
                                          _skipImageMessages(_singleViewIndex);
                                    }
                                  });
                                },
                                onLongPressStart: (details) {
                                  onMsgPressed(index, details);
                                  fn.unfocus();
                                },
                                child: ChatElement(
                                  message: message.message,
                                  type: message.type,
                                  userName: userName,
                                  stuName: studentName,
                                  isBacklog: true,
                                ),
                              );
                            },
                          );
                        }),
                      )
                    : (messages.isEmpty
                        ? Align(
                            alignment: Alignment.bottomCenter,
                            child: Text(I18n.t('no_messages')))
                        : GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: () {
                              String? autoVoiceText;
                              bool shouldInspire = false;
                              setState(() {
                                if (messages.isNotEmpty) {
                                  // Wait for one more tap after the last
                                  // non-image message has been shown.
                                  if (_isAutoInspire &&
                                      messages[_singleViewIndex].type !=
                                          Message.image) {
                                    bool hasMoreNonImage = false;
                                    for (int i = _singleViewIndex + 1;
                                        i < messages.length;
                                        i++) {
                                      if (messages[i].type != Message.image) {
                                        hasMoreNonImage = true;
                                        break;
                                      }
                                    }
                                    shouldInspire = !hasMoreNonImage;
                                  }
                                  _singleViewIndex =
                                      _singleViewIndex == messages.length - 1
                                          ? _singleViewIndex
                                          : _singleViewIndex + 1;
                                  if (messages[_singleViewIndex].type ==
                                      Message.image) {
                                    // change background
                                    _useBackground(
                                        messages[_singleViewIndex].message);
                                    // skip image
                                    _singleViewIndex =
                                        _skipImageMessages(_singleViewIndex);
                                  }
                                  if (_isAutoVoice &&
                                      messages[_singleViewIndex].type ==
                                          Message.assistant) {
                                    autoVoiceText =
                                        messages[_singleViewIndex].message;
                                  }
                                }
                              });
                              if (autoVoiceText != null) {
                                unawaited(getVoice(autoVoiceText!));
                              }
                              if (shouldInspire) {
                                unawaited(getMsg());
                              }
                            },
                            onLongPress: () {
                              setState(() {
                                _isListViewMode = true;
                              });
                            },
                            child: Column(children: [
                              const Spacer(),
                              Align(
                                alignment: Alignment.bottomCenter,
                                child: SingleChildScrollView(
                                  child: Padding(
                                    padding: const EdgeInsets.all(8.0),
                                    child: ChatElement(
                                      message:
                                          messages[_singleViewIndex].message,
                                      type: messages[_singleViewIndex].type,
                                      userName: userName,
                                      stuName: studentName,
                                    ),
                                  ),
                                ),
                              ),
                            ]))),
              ),
              // 折叠/展开输入栏按钮（backlog时用暗色背景）
              Container(
                padding: EdgeInsets.zero,
                color: _isListViewMode
                    ? Colors.black.withOpacity(0.3)
                    : Colors.transparent,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    IconButton(
                      icon: Icon(_showInputBar
                          ? Icons.keyboard_arrow_down
                          : Icons.keyboard_arrow_up),
                      color: const Color(0xffff899e),
                      onPressed: () {
                        setState(() {
                          _showInputBar = !_showInputBar;
                          if (_showInputBar) {
                            FocusScope.of(context).requestFocus(fn);
                          } else {
                            _isToolsExpanded = false;
                          }
                        });
                      },
                    ),
                  ],
                ),
              ),
              // 输入栏（折叠时全部隐藏）
              Container(
                padding:
                    _showInputBar ? const EdgeInsets.all(8.0) : EdgeInsets.zero,
                color: _showInputBar
                    ? Theme.of(context).colorScheme.surfaceBright
                    : Colors.transparent,
                child: _showInputBar
                    ? Row(
                        children: [
                          // text input field
                          Expanded(
                              child: TextField(
                                  focusNode: fn,
                                  controller: textController,
                                  onEditingComplete: () {
                                    if (textController.text.isEmpty &&
                                        userMsg.isNotEmpty) {
                                      sendMsg(true);
                                    } else if (textController.text.isNotEmpty) {
                                      sendMsg(false);
                                    }
                                  },
                                  decoration: InputDecoration(
                                    border: const OutlineInputBorder(),
                                    isCollapsed: true,
                                    contentPadding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 8,
                                    ),
                                    hintText: inputLock
                                        ? I18n.t('replying')
                                        : I18n.t('enter_message'),
                                  ))),
                          const SizedBox(width: 5),
                          // tools button
                          IconButton(
                            onPressed: () {
                              setState(() {
                                _isToolsExpanded = !_isToolsExpanded;
                              });
                            },
                            icon: const Icon(Icons.add_circle),
                            color: const Color(0xffff899e),
                          ),
                          const SizedBox(width: 5),
                          // send button
                          IconButton(
                            onPressed: () => sendMsg(true),
                            onLongPress: () => getMsg(),
                            icon: const Icon(Icons.send),
                            color: const Color(0xffff899e),
                          )
                        ],
                      )
                    : const SizedBox.shrink(),
              ),
              // 工具栏展开区域
              if (_isToolsExpanded)
                Container(
                  padding: const EdgeInsets.all(8.0),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.surfaceBright,
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                    children: [
                      _buildToolButton(
                        icon: Icons.list_alt,
                        label: I18n.t('generation_queue'),
                        onTap: () {
                          setState(() => _isToolsExpanded = false);
                          Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (context) => GenerationQueuePage(
                                onSetBackground: (reference) {
                                  if (mounted) {
                                    setState(() => _useBackground(reference));
                                  }
                                },
                              ),
                            ),
                          );
                        },
                      ),
                      _buildToolButton(
                        icon: _isAutoDraw ? Icons.brush : Icons.brush_outlined,
                        label: _isAutoDraw
                            ? I18n.t('auto_draw')
                            : I18n.t('manual_draw'),
                        onTap: () {
                          setState(() {
                            _isAutoDraw = !_isAutoDraw;
                            _isToolsExpanded = false;
                          });
                          setAutoDraw(_isAutoDraw);
                        },
                      ),
                      _buildToolButton(
                        icon: _isAutoVoice ? Icons.volume_up : Icons.volume_off,
                        label: _isAutoVoice
                            ? I18n.t('auto_voice')
                            : I18n.t('manual_voice'),
                        onTap: () {
                          setState(() {
                            _isAutoVoice = !_isAutoVoice;
                            _isToolsExpanded = false;
                          });
                          setAutoVoice(_isAutoVoice);
                        },
                      ),
                      _buildToolButton(
                        icon: _isAutoInspire
                            ? Icons.auto_awesome
                            : Icons.lightbulb_outline,
                        label: _isAutoInspire
                            ? I18n.t('auto_inspire')
                            : I18n.t('manual_inspire'),
                        onTap: () {
                          setState(() {
                            _isAutoInspire = !_isAutoInspire;
                            _isToolsExpanded = false;
                          });
                          setAutoInspire(_isAutoInspire);
                        },
                      ),
                      // Fullscreen button
                      _buildToolButton(
                        icon: _isFullScreen
                            ? Icons.fullscreen_exit
                            : Icons.fullscreen,
                        label: _isFullScreen
                            ? I18n.t('exit_fullscreen')
                            : I18n.t('enter_fullscreen'),
                        onTap: () {
                          setState(() {
                            _isFullScreen = !_isFullScreen;
                          });
                        },
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildToolButton({
    required IconData icon,
    required String label,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: const Color(0xffff899e),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(
              icon,
              color: Colors.white,
              size: 20,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            label,
            style: TextStyle(
              fontSize: 12,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }

  // 分离故事页面
  Widget _buildStoryPage() {
    return Scaffold(
      appBar: AppBar(
        title: Text(I18n.t('story_list'),
            style: const TextStyle(color: Colors.white)),
        flexibleSpace: Container(
          decoration: const BoxDecoration(color: Color(0xfff2a0ac)),
        ),
      ),
      body: Column(
        children: [
          ListTile(
            title: Text(I18n.t('story_operations'),
                style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    color: Colors.grey)),
          ),
          Padding(
            padding:
                const EdgeInsets.symmetric(horizontal: 16.0, vertical: 8.0),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                ElevatedButton.icon(
                  icon: const Icon(Icons.file_upload),
                  label: Text(I18n.t('import_story')),
                  onPressed: () async {
                    String? jsonString = await pickFile();
                    if (jsonString != null) {
                      await restoreHistoryFromJson(jsonString);
                      getHistorys().then((List<List<String>> results) {
                        setState(() {
                          historys = results;
                          historys.sort((a, b) =>
                              int.parse(b[1]).compareTo(int.parse(a[1])));
                        });
                        snackBarAlert(context, I18n.t('story_imported'));
                      });
                    }
                  },
                ),
                ElevatedButton.icon(
                  icon: const Icon(Icons.file_download),
                  label: Text(I18n.t('export_story')),
                  onPressed: () async {
                    if (currentStories.isEmpty) {
                      snackBarAlert(context, I18n.t('no_current_story'));
                      return;
                    }
                    final stories = List<List<String>>.from(currentStories);
                    for (final story in stories) {
                      final contents =
                          jsonToMsg(story[2]).map((m) => m.message).toList();
                      final success =
                          await downloadHistorytoJson(story[0], contents);
                      if (!context.mounted) return;
                      if (!success) return;
                    }
                    if (context.mounted) {
                      snackBarAlert(context, I18n.t('story_exported'));
                    }
                  },
                ),
              ],
            ),
          ),
          const Divider(),
          if (currentStories.isNotEmpty) ...[
            ListTile(
                title: Text(
                    '${I18n.t('enabled_stories')} (${currentStories.length})')),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(spacing: 8, children: [
                    for (final story in currentStories)
                      InputChip(
                          label: Text(story[0]),
                          onDeleted: () => _toggleStory(story)),
                  ])),
            ),
            const Divider(),
          ],
          ListTile(
            title: Text(I18n.t('story_pool'),
                style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    color: Colors.grey)),
          ),
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.symmetric(vertical: 8.0),
              itemCount: historys.length,
              itemBuilder: (context, index) {
                return Padding(
                  padding: const EdgeInsets.symmetric(
                      horizontal: 16.0, vertical: 4.0),
                  child: Card(
                    elevation: 2,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12.0),
                    ),
                    child: PopupMenuTheme(
                      data: PopupMenuThemeData(
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12.0),
                        ),
                      ),
                      child: ListTile(
                        leading: Checkbox(
                          value: currentStories
                              .any((story) => story[1] == historys[index][1]),
                          onChanged: (_) => _toggleStory(historys[index]),
                        ),
                        title: Text(getTimeStr(int.parse(historys[index][1]))),
                        subtitle: Text(historys[index][0]),
                        onTap: () => _toggleStory(historys[index]),
                        onLongPress: () {
                          showDialog(
                            context: context,
                            builder: (context) => AlertDialog(
                              title: Text(historys[index][0]),
                              content: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  ListTile(
                                    leading: const Icon(Icons.download),
                                    title: Text(I18n.t('load_into_chat')),
                                    onTap: () {
                                      Navigator.pop(context);
                                      loadHistory(historys[index][2]);
                                      setState(() {
                                        _currentIndex =
                                            0; // Switch to chat page
                                      });
                                    },
                                  ),
                                  ListTile(
                                    leading: const Icon(Icons.edit),
                                    title: Text(I18n.t('edit')),
                                    onTap: () {
                                      Navigator.pop(context);
                                      final story =
                                          List<String>.from(historys[index]);
                                      List<Message> storyMsgs =
                                          jsonToMsg(story[2]);
                                      Navigator.push(
                                        context,
                                        MaterialPageRoute(
                                          builder: (context) =>
                                              MsgEditor(msgs: storyMsgs),
                                        ),
                                      ).then((editedMsgs) async {
                                        if (editedMsgs != null) {
                                          String newJson =
                                              msgListToJson(editedMsgs);
                                          await updateHistory(
                                              story[1], newJson, story[0]);
                                          if (!mounted) return;
                                          if (currentStories.any(
                                              (item) => item[1] == story[1])) {
                                            setState(_invalidateConversation);
                                          }
                                          await _refreshHistoryList();
                                        }
                                      });
                                    },
                                  ),
                                  ListTile(
                                    leading: const Icon(Icons.delete),
                                    title: Text(I18n.t('delete')),
                                    onTap: () {
                                      Navigator.pop(context);
                                      showDialog(
                                        context: context,
                                        builder: (context) => AlertDialog(
                                          title: Text(I18n.t('delete_story')),
                                          content: Text(
                                              I18n.t('delete_story_confirm')),
                                          actions: [
                                            TextButton(
                                              onPressed: () =>
                                                  Navigator.pop(context),
                                              child: Text(I18n.t('cancel')),
                                            ),
                                            TextButton(
                                              onPressed: () async {
                                                final story = List<String>.from(
                                                    historys[index]);
                                                await _storySelectionWrite;
                                                await deleteHistory(
                                                    "history_${story[1]}");
                                                if (!mounted) return;
                                                setState(() {
                                                  if (currentStories.any(
                                                      (item) =>
                                                          item[1] ==
                                                          story[1])) {
                                                    _invalidateConversation();
                                                    currentStories.removeWhere(
                                                        (item) =>
                                                            item[1] ==
                                                            story[1]);
                                                  }
                                                  historys.removeWhere((item) =>
                                                      item[1] == story[1]);
                                                });
                                                Navigator.pop(context);
                                              },
                                              child: Text(I18n.t('delete')),
                                            ),
                                          ],
                                        ),
                                      );
                                    },
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  // 分离角色页面
  Widget _buildStudentsPage() {
    ImageProvider getAvatarImage(String avatar) {
      if (_avatarImageCache.containsKey(avatar)) {
        return _avatarImageCache[avatar]!;
      }
      final imageProvider = avatarImageProvider(avatar);
      _avatarImageCache[avatar] = imageProvider;
      return imageProvider;
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(I18n.t('character_list'),
            style: const TextStyle(color: Colors.white)),
        flexibleSpace: Container(
          decoration: const BoxDecoration(color: Color(0xfff2a0ac)),
        ),
      ),
      body: ListView(
        padding: const EdgeInsets.symmetric(vertical: 8.0),
        children: [
          ListTile(
            title: Text(I18n.t('character_operations'),
                style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    color: Colors.grey)),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16.0),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                ElevatedButton.icon(
                    icon: const Icon(Icons.file_upload),
                    label: Text(I18n.t('import_character')),
                    onPressed: () async {
                      // 显示加载对话框
                      showDialog(
                        context: context,
                        barrierDismissible: false,
                        builder: (BuildContext context) {
                          return AlertDialog(
                            content: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const CircularProgressIndicator(),
                                const SizedBox(height: 16),
                                Text(I18n.t('importing_character')),
                              ],
                            ),
                          );
                        },
                      );
                      await loadCharacterCard(context);
                      clearMsg(false);
                      if (!context.mounted) return;
                      Navigator.pop(context);
                    }),
                ElevatedButton.icon(
                    icon: const Icon(Icons.file_download),
                    label: Text(I18n.t('export_character')),
                    onPressed: () async {
                      // 显示加载对话框
                      showDialog(
                        context: context,
                        barrierDismissible: false,
                        builder: (BuildContext context) {
                          return AlertDialog(
                            content: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                const CircularProgressIndicator(),
                                const SizedBox(height: 16),
                                Text(I18n.t('exporting_character')),
                              ],
                            ),
                          );
                        },
                      );
                      await downloadCharacterCard(
                        context,
                      );
                      if (!context.mounted) return;
                      Navigator.pop(context);
                    }),
              ],
            ),
          ),
          const Divider(),
          ListTile(
            title: Text(I18n.t('current_character'),
                style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    color: Colors.grey)),
          ),
          Padding(
            padding:
                const EdgeInsets.symmetric(horizontal: 16.0, vertical: 4.0),
            child: Card(
              elevation: 2,
              clipBehavior: Clip.antiAlias,
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12.0),
              ),
              child: Container(
                decoration: BoxDecoration(
                  image: DecorationImage(
                    image: getAvatarImage(avatar),
                    fit: BoxFit.cover,
                    colorFilter: ColorFilter.mode(
                        Colors.black.withOpacity(0.4), BlendMode.darken),
                  ),
                ),
                child: ListTile(
                  title: Text(studentName,
                      style: const TextStyle(
                          color: Colors.white, fontWeight: FontWeight.bold)),
                  subtitle: Text(
                    messages.isNotEmpty ? messages.first.message : "",
                    style: const TextStyle(color: Colors.white70),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // Edit Prompt
                      IconButton(
                        icon: const Icon(Icons.edit, color: Colors.white),
                        onPressed: () {
                          Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (context) => const PromptEditor(),
                            ),
                          ).then((_) {
                            clearMsg(false);
                            getStudents().then((List<List<String>> results) {
                              setState(() {
                                students = results;
                                students.sort((a, b) => a[0].compareTo(b[0]));
                              });
                            });
                          });
                        },
                      ),
                      // Save Character
                      IconButton(
                        icon: const Icon(Icons.save_as, color: Colors.white),
                        onPressed: () async {
                          addStudent(
                            studentName,
                            avatar,
                            await getOriginalMsg(),
                            await getPrompt(),
                            await getDrawCharPrompt(),
                            await getVitsPrompt(),
                            drawLora: await getDrawLora(),
                            vitsPromptText: await getVitsPromptText(),
                          );
                        },
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
          const Divider(),
          ListTile(
            title: Text(I18n.t('character_pool'),
                style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    color: Colors.grey)),
          ),
          ListView.builder(
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            itemCount: students.length,
            itemBuilder: (context, index) {
              final studentAvatar = students[index][1];
              return Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 16.0, vertical: 4.0),
                child: Card(
                  elevation: 2,
                  clipBehavior: Clip.antiAlias,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12.0),
                  ),
                  child: Container(
                    decoration: BoxDecoration(
                      image: DecorationImage(
                        image: getAvatarImage(studentAvatar),
                        fit: BoxFit.cover,
                        colorFilter: ColorFilter.mode(
                            Colors.black.withOpacity(0.4), BlendMode.darken),
                      ),
                    ),
                    child: ListTile(
                      title: Text(students[index][0],
                          style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.bold)),
                      subtitle: Text(
                        students[index][2],
                        style: const TextStyle(color: Colors.white70),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onTap: () async {
                        final student = List<String>.from(students[index]);
                        final operation = ++_characterSwitchOperation;
                        _characterSwitchWrite =
                            _characterSwitchWrite.catchError((Object error) {
                          debugPrint(
                              'Previous character switch failed: $error');
                        }).then((_) async {
                          if (operation != _characterSwitchOperation) {
                            return;
                          }
                          await Future.wait<void>([
                            setStudentName(student[0]),
                            setAvatar(student[1]),
                            setOriginalMsg(student[2]),
                            setPrompt(student[3]),
                            setDrawCharPrompt(student[5]),
                            setVitsPrompt(student[6]),
                            setDrawLora(student[7]),
                            setVitsPromptText(student[8]),
                            setActiveStudentTimestamp(student[4]),
                          ]);
                          if (!mounted ||
                              operation != _characterSwitchOperation) {
                            return;
                          }
                          await clearMsg(true);
                          if (!mounted ||
                              operation != _characterSwitchOperation) {
                            return;
                          }
                          setState(() {
                            _currentIndex = 0; // Switch to chat page
                          });
                        });
                        await _characterSwitchWrite;
                      },
                      onLongPress: () => showDialog(
                        context: context,
                        builder: (context) => AlertDialog(
                          title: Text(I18n.t('delete_character')),
                          content: Text(I18n.t('delete_character_confirm')),
                          actions: [
                            TextButton(
                              onPressed: () => Navigator.pop(context),
                              child: Text(I18n.t('cancel')),
                            ),
                            TextButton(
                              onPressed: () async {
                                final key =
                                    "student_${students[index][4]}_${students[index][0]}";
                                await deleteStudent(key);
                                if (!mounted) return;
                                setState(() {
                                  students.removeWhere((student) =>
                                      "student_${student[4]}_${student[0]}" ==
                                      key);
                                });
                                Navigator.pop(context);
                              },
                              child: Text(I18n.t('delete')),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  // Settings page
  Widget _buildSettingsPage() {
    return Scaffold(
      appBar: AppBar(
        title: Text(I18n.t('settings'),
            style: const TextStyle(color: Colors.white)),
        flexibleSpace: Container(
          decoration: const BoxDecoration(color: Color(0xfff2a0ac)),
        ),
        actions: [
          ValueListenableBuilder<ThemeMode>(
            valueListenable: themeModeNotifier,
            builder: (context, mode, child) {
              final isDark = mode == ThemeMode.dark ||
                  (mode == ThemeMode.system &&
                      MediaQuery.platformBrightnessOf(context) ==
                          Brightness.dark);
              return IconButton(
                icon: Icon(isDark ? Icons.light_mode : Icons.dark_mode),
                color: Colors.white,
                tooltip: isDark ? I18n.t('light_mode') : I18n.t('dark_mode'),
                onPressed: () {
                  final newMode = isDark ? ThemeMode.light : ThemeMode.dark;
                  themeModeNotifier.value = newMode;
                  SharedPreferences.getInstance().then((prefs) {
                    prefs.setString('theme_mode',
                        newMode == ThemeMode.light ? 'light' : 'dark');
                  });
                },
              );
            },
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.symmetric(vertical: 8.0, horizontal: 16.0),
        children: [
          ListTile(
            title: Text(I18n.t('general_settings'),
                style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    color: Colors.grey)),
          ),
          const SizedBox(height: 8),
          Card(
            elevation: 2,
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12.0)),
            child: ListTile(
              leading: const Icon(Icons.language),
              title: Text(I18n.t('language')),
              onTap: () {
                showDialog(
                    context: context,
                    builder: (context) {
                      return SimpleDialog(
                        title: Text(I18n.t('language')),
                        children: [
                          SimpleDialogOption(
                            onPressed: () {
                              setLanguage('zh');
                              setState(() {
                                I18n.locale = 'zh';
                              });
                              Navigator.pop(context);
                            },
                            child: const Text('中文'),
                          ),
                          SimpleDialogOption(
                            onPressed: () {
                              setLanguage('en');
                              setState(() {
                                I18n.locale = 'en';
                              });
                              Navigator.pop(context);
                            },
                            child: const Text('English'),
                          ),
                        ],
                      );
                    });
              },
            ),
          ),
          const SizedBox(height: 8),
          Card(
            elevation: 2,
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12.0)),
            child: ListTile(
              leading: const Icon(Icons.backup),
              title: Text(I18n.t('backup_config')),
              onTap: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (context) => WebdavPage(
                      currentMessages: msgListToJson(messages),
                      onConfigRestored: reloadApplicationAfterRestore,
                      onRefresh: (String jsonString) {
                        setState(() {
                          _invalidateConversation();
                          messages.clear();
                          messages.addAll(jsonToMsg(jsonString));
                        });
                        unawaited(_saveTempHistory());
                      },
                    ),
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 8),
          Card(
            elevation: 2,
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12.0)),
            child: ListTile(
              leading: const Icon(Icons.settings),
              title: Text(I18n.t('model_config')),
              onTap: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (context) => ConfigPage(
                        updateFunc: updateConfig, currentConfig: config),
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 8),
          Card(
            elevation: 2,
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12.0)),
            child: ListTile(
              leading: const Icon(Icons.format_shapes),
              title: Text(I18n.t('format_config')),
              onTap: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (context) => const FormatConfigPage(),
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 8),
          Card(
            elevation: 2,
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12.0)),
            child: ListTile(
              leading: const Icon(Icons.display_settings),
              title: Text(I18n.t('display_settings')),
              onTap: () {
                _showDisplaySettings();
              },
            ),
          ),
          ListTile(
            title: Text(I18n.t('feature_settings'),
                style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    color: Colors.grey)),
          ),
          const SizedBox(height: 8),
          Card(
            elevation: 2,
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12.0)),
            child: ListTile(
              leading: const Icon(Icons.draw),
              title: Text(I18n.t('drawing_config')),
              onTap: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (context) => FutureBuilder(
                      future: getSdConfig(),
                      builder: (context, snapshot) {
                        if (snapshot.connectionState ==
                            ConnectionState.waiting) {
                          return const Center(
                              child: CircularProgressIndicator());
                        } else if (snapshot.hasError) {
                          return Center(
                              child: Text('Error: ${snapshot.error}'));
                        } else {
                          return SdConfigPage(sdConfig: snapshot.data!);
                        }
                      },
                    ),
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 8),
          Card(
            elevation: 2,
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12.0)),
            child: ListTile(
              leading: const Icon(Icons.speaker),
              title: Text(I18n.t('voice_config')),
              onTap: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (context) => FutureBuilder(
                      future: getVitsConfig(),
                      builder: (context, snapshot) {
                        if (snapshot.connectionState ==
                            ConnectionState.waiting) {
                          return const Center(
                              child: CircularProgressIndicator());
                        } else if (snapshot.hasError) {
                          return Center(
                              child: Text('Error: ${snapshot.error}'));
                        } else {
                          return VitsConfigPage(vitsConfig: snapshot.data!);
                        }
                      },
                    ),
                  ),
                );
              },
            ),
          ),
          ListTile(
            title: Text(I18n.t('about'),
                style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    color: Colors.grey)),
          ),
          const SizedBox(height: 8),
          Card(
            elevation: 2,
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12.0)),
            child: ListTile(
              leading: const Icon(Icons.info),
              title: Text(I18n.t('about')),
              onTap: () {
                showDialog(
                  context: context,
                  builder: (context) => AlertDialog(
                    title: Text(I18n.t('about')),
                    content: SingleChildScrollView(
                      child: Text(
                          'MoeTalk $appVersion\n\n${I18n.t('about_text')}'),
                    ),
                    actions: [
                      TextButton(
                        onPressed: () => Navigator.pop(context),
                        child: const Text('OK'),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 8),
          Card(
            elevation: 2,
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12.0)),
            child: ListTile(
              leading: const Icon(Icons.feedback),
              title: Text(I18n.t('feedback')),
              onTap: () {
                launchUrlString('https://github.com/shinnpuru/MoeTalk/issues');
              },
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    Widget currentPage;
    switch (_currentIndex) {
      case 0:
        currentPage = _buildChatPage();
        break;
      case 1:
        currentPage = _buildStoryPage();
        break;
      case 2:
        currentPage = _buildStudentsPage();
        break;
      case 3:
        currentPage = _buildSettingsPage();
        break;
      default:
        currentPage = _buildChatPage();
    }

    return Scaffold(
      body: currentPage,
      bottomNavigationBar: _isFullScreen
          ? null
          : BottomNavigationBar(
              currentIndex: _currentIndex,
              onTap: (index) {
                setState(() {
                  _currentIndex = index;
                });
                if (index == 1) unawaited(_refreshHistoryList());
                if (index == 2) unawaited(_refreshStudentList());
              },
              type: BottomNavigationBarType.fixed,
              selectedItemColor: const Color(0xfff2a0ac),
              unselectedItemColor: Colors.grey,
              items: [
                BottomNavigationBarItem(
                  icon: const Icon(Icons.chat),
                  label: I18n.t('chat'),
                ),
                BottomNavigationBarItem(
                  icon: const Icon(Icons.book),
                  label: I18n.t('story'),
                ),
                BottomNavigationBarItem(
                  icon: const Icon(Icons.people),
                  label: I18n.t('role'),
                ),
                BottomNavigationBarItem(
                  icon: const Icon(Icons.settings),
                  label: I18n.t('settings'),
                ),
              ],
            ),
    );
  }
}
