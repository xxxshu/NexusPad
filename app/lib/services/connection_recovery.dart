import 'package:flutter/widgets.dart';

/// 统一被动断连 UI 恢复入口。
///
/// `WsService` 在被动断连时只负责会话状态清理与原生资源释放，然后调用
/// [notifyPassiveDisconnect]，由本类完成两件 UI 职责：
///
/// 1. 导航复位：通过全局 [navigatorKey] 从任意深度页面回到根路由
///    （连接方式选择页）。
/// 2. 复用现有「已断开连接」snackbar：[showDisconnectedNotice] 由
///    ConnectionScreen 注册，指向其既有的 `_showDisconnectedNotice`。
///
/// 幂等：同一会话内只提示一次；新会话建立（获得控制权）时由
/// [resetForNewSession] 复位提示闩锁。主动断开（用户点击断开）不经过本入口，
/// 因此不会误弹「已断开连接」。
class ConnectionRecovery {
  ConnectionRecovery._();

  /// 全局导航 key，挂载在 MaterialApp 上（main.dart）。
  static final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();

  /// 现有「已断开连接」提示回调，由 ConnectionScreen 注册/注销。
  static void Function()? showDisconnectedNotice;

  static bool _noticePendingForSession = false;

  /// 新会话获得控制权时调用，复位提示闩锁。
  static void resetForNewSession() {
    _noticePendingForSession = false;
  }

  /// 被动断连：回到连接方式选择页并复用现有提示。
  ///
  /// 重复调用幂等（同一会话只提示一次）。navigatorKey 未挂载（如单元测试）
  /// 或提示回调未注册时，安全降级为无操作。
  static void notifyPassiveDisconnect() {
    if (_noticePendingForSession) return;
    _noticePendingForSession = true;

    final navigator = navigatorKey.currentState;
    if (navigator != null) {
      navigator.popUntil((route) => route.isFirst);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      showDisconnectedNotice?.call();
    });
    // 显式调度下一帧：保证提示在导航复位后的首帧呈现（也保证测试环境可泵送）。
    WidgetsBinding.instance.scheduleFrame();
  }
}
