import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

class LoadingDialog extends StatefulWidget {
  const LoadingDialog();

  @override
  State<LoadingDialog> createState() => _LoadingDialogState();
}

class _LoadingDialogState extends State<LoadingDialog> with TickerProviderStateMixin {
  late final AnimationController _controller;
  late final Ticker _ticker;
  Duration? _startTime;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      duration: CircularProgressIndicator.defaultAnimationDuration,
      vsync: this,
    );
    _ticker = createTicker(_onTick);
    unawaited(_ticker.start());
  }

  void _onTick(Duration _) {
    // Ignore timeDilation so the spinner runs at normal speed when animations are disabled.
    final now = SchedulerBinding.instance.currentSystemFrameTimeStamp;
    if (_startTime == null || now < _startTime!) {
      _startTime = now;
    }
    final period = CircularProgressIndicator.defaultAnimationDuration.inMicroseconds;
    _controller.value = ((now - _startTime!).inMicroseconds % period) / period;
  }

  @override
  void dispose() {
    _ticker.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      child: Center(
        child: CircularProgressIndicator(controller: _controller),
      ),
    );
  }
}
