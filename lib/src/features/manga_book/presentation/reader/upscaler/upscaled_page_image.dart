// Copyright (c) 2026 Contributors to the Suwayomi project
//
// This Source Code Form is subject to the terms of the Mozilla Public
// License, v. 2.0. If a copy of the MPL was not distributed with this
// file, You can obtain one at http://mozilla.org/MPL/2.0/.

import 'dart:async';
import 'dart:ui' as ui;

import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'local_page_upscaler.dart';
import 'page_upscaler_provider.dart';
import 'page_upscaler_shader.dart';

/// Drop-in replacement for [Image] inside the manga reader that applies the
/// selected [PageUpscalerMode]:
///
/// - [PageUpscalerMode.off]: stock [Image] with zero extra overhead.
/// - [PageUpscalerMode.sharp] / [PageUpscalerMode.lineArt]: real-time GPU
///   fragment shader drawn directly from the decoded [ui.Image] texture.
/// - [PageUpscalerMode.ai2x]: on-device LiteRT 2x neural super-resolution &
///   JPEG denoising, displaying the original page immediately and swapping
///   gaplessly to the 2x restored bitmap once ready (or instantly when
///   prefetched).
class UpscaledPageImage extends StatefulWidget {
  const UpscaledPageImage({
    super.key,
    required this.image,
    this.fit,
    this.alignment = Alignment.center,
    this.width,
    this.height,
    this.gaplessPlayback = false,
    this.frameBuilder,
    this.errorBuilder,
  });

  final ImageProvider image;
  final BoxFit? fit;
  final AlignmentGeometry alignment;
  final double? width;
  final double? height;
  final bool gaplessPlayback;
  final ImageFrameBuilder? frameBuilder;
  final ImageErrorWidgetBuilder? errorBuilder;

  @override
  State<UpscaledPageImage> createState() => _UpscaledPageImageState();
}

class _UpscaledPageImageState extends State<UpscaledPageImage> {
  ui.FragmentProgram? _program = PageUpscalerShaderCache.cached;
  ui.FragmentShader? _shader;

  ProviderContainer? _container;
  ProviderSubscription<PageUpscalerMode>? _modeSubscription;
  PageUpscalerMode _mode = PageUpscalerMode.off;

  ImageStream? _imageStream;
  ImageStreamListener? _streamListener;
  ImageInfo? _imageInfo;
  Object? _lastError;
  StackTrace? _lastStackTrace;
  int? _frameNumber;
  bool _wasSynchronouslyLoaded = false;

  bool _listening = false;
  bool _inBuild = false;
  bool _resolving = false;

  // On-device AI 2x upscaler state.
  ImageProvider? _aiUpscaledProvider;
  ImageProvider? _aiResolvedForSource;
  int _aiRequestGen = 0;

  @override
  void initState() {
    super.initState();
    _ensureShaderLoaded();
  }

  void _ensureShaderLoaded() {
    _program ??= PageUpscalerShaderCache.cached;
    if (_program != null) {
      _shader ??= _program!.fragmentShader();
      return;
    }
    unawaited(
      PageUpscalerShaderCache.load().then((program) {
        if (!mounted || program == null) return;
        setState(() {
          _program = program;
          _shader ??= program.fragmentShader();
        });
      }),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    ProviderContainer? nextContainer;
    try {
      nextContainer = ProviderScope.containerOf(context, listen: true);
    } catch (_) {
      nextContainer = null;
    }
    if (!identical(nextContainer, _container)) {
      _modeSubscription?.close();
      _modeSubscription = null;
      _container = nextContainer;
      if (nextContainer != null) {
        try {
          _modeSubscription = nextContainer.listen<PageUpscalerMode>(
            pageUpscalerModeProvider,
            (previous, next) {
              if (!mounted || next == _mode) return;
              setState(() {
                _mode = next;
                if (_shouldUseShader(next)) {
                  _clearAiState();
                  _resolveImageSafely();
                } else if (next.isNeural) {
                  _syncOrRequestAiUpscale(allowSetState: false);
                } else {
                  _clearAiState();
                }
              });
            },
          );
          _mode = nextContainer.read(pageUpscalerModeProvider);
        } catch (_) {
          _modeSubscription?.close();
          _modeSubscription = null;
          _mode = PageUpscalerMode.off;
        }
      } else {
        _mode = PageUpscalerMode.off;
      }
    }
    if (_shouldUseShader(_mode)) {
      _clearAiState();
      _resolveImageSafely();
    } else if (_mode.isNeural) {
      _syncOrRequestAiUpscale(allowSetState: false);
    } else {
      _clearAiState();
    }
  }

  @override
  void didUpdateWidget(UpscaledPageImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_shouldUseShader(_mode)) {
      if (oldWidget.image != widget.image ||
          oldWidget.width != widget.width ||
          oldWidget.height != widget.height ||
          !_listening) {
        _resolveImageSafely();
      }
    } else if (_mode.isNeural) {
      if (oldWidget.image != widget.image ||
          _aiResolvedForSource != widget.image) {
        _syncOrRequestAiUpscale(allowSetState: false);
      }
    }
  }

  bool _shouldUseShader(PageUpscalerMode mode) =>
      mode.isShader && _shader != null;

  void _clearAiState() {
    _aiRequestGen++;
    _aiUpscaledProvider = null;
    _aiResolvedForSource = null;
  }

  void _syncOrRequestAiUpscale({required bool allowSetState}) {
    if (!LocalPageUpscaler.isSupported) {
      _clearAiState();
      return;
    }
    if (_aiResolvedForSource == widget.image) {
      return;
    }

    final gen = ++_aiRequestGen;
    _aiResolvedForSource = widget.image;
    _aiUpscaledProvider = null;

    final desc = LocalPageUpscaler.describeImageProvider(widget.image);
    if (!desc.canResolve) return;

    final syncPath = desc.syncFilePath;
    if (syncPath != null) {
      final cached = LocalPageUpscaler.peekCached(
        syncPath,
        cropBorders: desc.cropBorders,
        cropThreshold: desc.cropThreshold,
      );
      if (cached != null) {
        if (cached.hasOutput) {
          _aiUpscaledProvider = LocalPageUpscaler.buildOutputProvider(
            cached,
            baseScale: desc.baseScale,
          );
        }
        return;
      }
    }

    unawaited(_runAiUpscaleAsync(gen, desc));
  }

  Future<void> _runAiUpscaleAsync(
    int gen,
    AiUpscaleSourceDescriptor desc,
  ) async {
    String? filePath = desc.syncFilePath;
    if (filePath == null && desc.resolveAsyncFilePath != null) {
      try {
        filePath = await desc.resolveAsyncFilePath!();
      } catch (_) {
        filePath = null;
      }
    }
    if (!mounted || gen != _aiRequestGen || filePath == null || filePath.isEmpty) {
      return;
    }

    final result = await LocalPageUpscaler.upscalePage(
      filePath,
      cropBorders: desc.cropBorders,
      cropThreshold: desc.cropThreshold,
      highPriority: true,
    );
    if (!mounted || gen != _aiRequestGen) return;
    if (result == null || !result.hasOutput) return;

    final provider = LocalPageUpscaler.buildOutputProvider(
      result,
      baseScale: desc.baseScale,
    );
    setState(() {
      _aiUpscaledProvider = provider;
    });
  }

  void _resolveImageSafely() {
    _resolving = true;
    try {
      _resolveImage();
    } finally {
      _resolving = false;
    }
  }

  void _resolveImage() {
    final newStream = widget.image.resolve(
      createLocalImageConfiguration(
        context,
        size: widget.width != null && widget.height != null
            ? Size(widget.width!, widget.height!)
            : null,
      ),
    );
    if (newStream.key == _imageStream?.key && _listening) return;

    _stopListening();
    if (!widget.gaplessPlayback) {
      _replaceImageInfo(null);
      _frameNumber = null;
    }
    _lastError = null;
    _lastStackTrace = null;
    _wasSynchronouslyLoaded = false;

    final listener = ImageStreamListener(
      _handleImageFrame,
      onError: _handleImageError,
    );
    _streamListener = listener;
    _imageStream = newStream;
    _listening = true;
    newStream.addListener(listener);
  }

  void _stopListening() {
    if (_listening && _imageStream != null && _streamListener != null) {
      _imageStream!.removeListener(_streamListener!);
    }
    _listening = false;
    _streamListener = null;
  }

  void _replaceImageInfo(ImageInfo? next) {
    final previous = _imageInfo;
    _imageInfo = next;
    previous?.dispose();
  }

  void _handleImageFrame(ImageInfo imageInfo, bool synchronousCall) {
    if (!mounted) {
      imageInfo.dispose();
      return;
    }
    final nextFrame = _frameNumber == null ? 0 : _frameNumber! + 1;
    if (synchronousCall && _imageInfo == null) {
      _wasSynchronouslyLoaded = true;
    }
    if (synchronousCall && (_inBuild || _resolving)) {
      _replaceImageInfo(imageInfo);
      _frameNumber = nextFrame;
      _lastError = null;
      _lastStackTrace = null;
      return;
    }
    setState(() {
      _replaceImageInfo(imageInfo);
      _frameNumber = nextFrame;
      _lastError = null;
      _lastStackTrace = null;
    });
  }

  void _handleImageError(Object error, StackTrace? stackTrace) {
    if (!mounted) return;
    if (_inBuild || _resolving) {
      _lastError = error;
      _lastStackTrace = stackTrace;
      return;
    }
    setState(() {
      _lastError = error;
      _lastStackTrace = stackTrace;
    });
  }

  @override
  void dispose() {
    _aiRequestGen++;
    _modeSubscription?.close();
    _modeSubscription = null;
    _container = null;
    _stopListening();
    _replaceImageInfo(null);
    _shader?.dispose();
    _shader = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final mode = _mode;

    if (mode == PageUpscalerMode.off || mode.isNeural) {
      if (_listening) {
        _stopListening();
        _replaceImageInfo(null);
        _frameNumber = null;
        _lastError = null;
        _lastStackTrace = null;
        _wasSynchronouslyLoaded = false;
      }
      final effectiveImage = (mode.isNeural && _aiUpscaledProvider != null)
          ? _aiUpscaledProvider!
          : widget.image;
      return Image(
        image: effectiveImage,
        fit: widget.fit,
        alignment: widget.alignment,
        width: widget.width,
        height: widget.height,
        // Keep the original page painted until the 2x AI output finishes decoding.
        gaplessPlayback: widget.gaplessPlayback || mode.isNeural,
        filterQuality: mode.isNeural
            ? FilterQuality.medium
            : FilterQuality.low,
        frameBuilder: widget.frameBuilder,
        errorBuilder: widget.errorBuilder,
      );
    }

    if (_shader == null) {
      _ensureShaderLoaded();
      return Image(
        image: widget.image,
        fit: widget.fit,
        alignment: widget.alignment,
        width: widget.width,
        height: widget.height,
        gaplessPlayback: widget.gaplessPlayback,
        frameBuilder: widget.frameBuilder,
        errorBuilder: widget.errorBuilder,
      );
    }

    if (!_listening) {
      _inBuild = true;
      try {
        _resolveImageSafely();
      } finally {
        _inBuild = false;
      }
    }

    if (_lastError != null && widget.errorBuilder != null) {
      return widget.errorBuilder!(context, _lastError!, _lastStackTrace);
    }

    final info = _imageInfo;
    final resolvedAlignment = widget.alignment.resolve(
      Directionality.maybeOf(context),
    );

    Widget result;
    if (info == null) {
      result = SizedBox(width: widget.width, height: widget.height);
    } else {
      final naturalSize = Size(
        info.image.width / info.scale,
        info.image.height / info.scale,
      );
      result = LayoutBuilder(
        builder: (context, constraints) {
          final targetConstraints = BoxConstraints.tightFor(
            width: widget.width,
            height: widget.height,
          ).enforce(constraints);
          final paintSize = targetConstraints
              .constrainSizeAndAttemptToPreserveAspectRatio(naturalSize);
          return SizedBox(
            width: paintSize.width,
            height: paintSize.height,
            child: CustomPaint(
              painter: _UpscaledImagePainter(
                image: info.image,
                shader: _shader!,
                mode: mode,
                fit: widget.fit ?? BoxFit.scaleDown,
                alignment: resolvedAlignment,
              ),
            ),
          );
        },
      );
    }

    if (widget.frameBuilder != null) {
      result = widget.frameBuilder!(
        context,
        result,
        _frameNumber,
        _wasSynchronouslyLoaded,
      );
    }
    return result;
  }
}

class _UpscaledImagePainter extends CustomPainter {
  _UpscaledImagePainter({
    required this.image,
    required this.shader,
    required this.mode,
    required this.fit,
    required this.alignment,
  });

  final ui.Image image;
  final ui.FragmentShader shader;
  final PageUpscalerMode mode;
  final BoxFit fit;
  final Alignment alignment;

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    final imgW = image.width.toDouble();
    final imgH = image.height.toDouble();
    if (imgW <= 0 || imgH <= 0) return;

    final srcSize = Size(imgW, imgH);
    final fitted = applyBoxFit(fit, srcSize, size);
    final srcRect = alignment.inscribe(fitted.source, Offset.zero & srcSize);
    final dstRect = alignment.inscribe(fitted.destination, Offset.zero & size);
    if (dstRect.isEmpty || srcRect.isEmpty) return;

    shader
      ..setFloat(0, dstRect.width)
      ..setFloat(1, dstRect.height)
      ..setFloat(2, imgW)
      ..setFloat(3, imgH)
      ..setFloat(4, srcRect.left / imgW)
      ..setFloat(5, srcRect.top / imgH)
      ..setFloat(6, srcRect.width / imgW)
      ..setFloat(7, srcRect.height / imgH)
      ..setFloat(8, mode.shaderMode)
      ..setFloat(9, mode.strength)
      ..setImageSampler(0, image);

    // Disable SDF anti-aliasing on shader quads so Impeller keeps pixel-exact
    // FlutterFragCoord alignment under Transform / Guided Mode zoom matrices.
    final paint = Paint()
      ..shader = shader
      ..isAntiAlias = false;

    canvas.save();
    canvas.translate(dstRect.left, dstRect.top);
    canvas.drawRect(Offset.zero & dstRect.size, paint);
    canvas.restore();
  }

  @override
  bool shouldRepaint(_UpscaledImagePainter oldDelegate) =>
      oldDelegate.image != image ||
      oldDelegate.mode != mode ||
      oldDelegate.fit != fit ||
      oldDelegate.alignment != alignment ||
      oldDelegate.shader != shader;
}
