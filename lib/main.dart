import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';
import 'package:image_picker/image_picker.dart';
import 'package:http/http.dart' as http;

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const AutoFaceSwapWebApp());
}

class AutoFaceSwapWebApp extends StatelessWidget {
  const AutoFaceSwapWebApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: const Color(0xFF0F1115),
        colorScheme: const ColorScheme.dark(primary: Color(0xFF6C5CE7)),
      ),
      home: const WebAutoSwapScreen(),
    );
  }
}

enum ItemStatus { waiting, processing, done, error }

class BatchItem {
  final File file;
  ItemStatus status;
  Uint8List? resultBytes;

  BatchItem({required this.file, this.status = ItemStatus.waiting});
}

class WebAutoSwapScreen extends StatefulWidget {
  const WebAutoSwapScreen({super.key});

  @override
  State<WebAutoSwapScreen> createState() => _WebAutoSwapScreenState();
}

class _WebAutoSwapScreenState extends State<WebAutoSwapScreen> {
  final ImagePicker _picker = ImagePicker();
  InAppWebViewController? _webController;

  File? _sourceFace;
  List<BatchItem> _targets = [];
  bool _isRunning = false;
  bool _showWebDebug = false;
  int _completedCount = 0;
  String _statusLog = 'Sẵn sàng';

  // Hàm lưu trực tiếp ảnh vào thư mục Pictures/AIFaceSwap_Auto của Android
  Future<void> _saveImageToGallery(Uint8List bytes, int index) async {
    try {
      final dir = Directory('/storage/emulated/0/Pictures/AIFaceSwap_Auto');
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      final timestamp = DateTime.now().millisecondsSinceEpoch;
      final file = File('${dir.path}/faceswap_${timestamp}_$index.jpg');
      await file.writeAsBytes(bytes);
    } catch (_) {
      // Dự phòng lưu vào thư mục Download nếu Android chặn quyền ghi Pictures
      final fallbackDir = Directory('/storage/emulated/0/Download');
      final timestamp = DateTime.now().millisecondsSinceEpoch;
      final file = File('${fallbackDir.path}/faceswap_${timestamp}_$index.jpg');
      await file.writeAsBytes(bytes);
    }
  }

  Future<void> _pickSourceFace() async {
    if (_isRunning) return;
    final XFile? picked = await _picker.pickImage(source: ImageSource.gallery, imageQuality: 90);
    if (picked != null) {
      setState(() => _sourceFace = File(picked.path));
    }
  }

  Future<void> _pickTargets() async {
    if (_isRunning) return;
    final List<XFile> pickedList = await _picker.pickMultiImage(limit: 20, imageQuality: 90);
    if (pickedList.isNotEmpty) {
      setState(() {
        _targets = pickedList.take(20).map((x) => BatchItem(file: File(x.path))).toList();
        _completedCount = 0;
      });
    }
  }

  Future<void> _startBatchAutomation() async {
    if (_sourceFace == null || _targets.isEmpty || _webController == null || _isRunning) return;

    setState(() {
      _isRunning = true;
      _completedCount = 0;
    });

    final String sourceBase64 = base64Encode(await _sourceFace!.readAsBytes());

    for (int i = 0; i < _targets.length; i++) {
      if (!mounted || !_isRunning) break;

      setState(() {
        _targets[i].status = ItemStatus.processing;
        _statusLog = 'Đang tải trang cho ảnh ${i + 1}/${_targets.length}...';
      });

      try {
        await _webController!.loadUrl(
          urlRequest: URLRequest(url: WebUri('https://aifaceswap.io/')),
        );
        await Future.delayed(const Duration(seconds: 4));

        final String targetBase64 = base64Encode(await _targets[i].file.readAsBytes());

        setState(() => _statusLog = 'Đang nạp ảnh ${i + 1} vào web...');

        final String injectUploadAndClickJs = """
          (async function() {
            function base64ToFile(b64, name) {
              const byteChars = atob(b64);
              const byteNums = new Array(byteChars.length);
              for (let j = 0; j < byteChars.length; j++) byteNums[j] = byteChars.charCodeAt(j);
              return new File([new Uint8Array(byteNums)], name, { type: 'image/jpeg' });
            }
            function setInput(el, file) {
              const dt = new DataTransfer();
              dt.items.add(file);
              el.files = dt.files;
              el.dispatchEvent(new Event('change', { bubbles: true }));
            }

            const inputs = document.querySelectorAll('input[type="file"]');
            if (inputs.length < 2) return 'NO_INPUTS';

            setInput(inputs[0], base64ToFile('$targetBase64', 'target_$i.jpg'));
            await new Promise(r => setTimeout(r, 1200));
            setInput(inputs[1], base64ToFile('$sourceBase64', 'source.jpg'));
            await new Promise(r => setTimeout(r, 1500));

            const btns = Array.from(document.querySelectorAll('button'));
            const startBtn = btns.find(b => {
              const txt = (b.innerText || '').toLowerCase();
              return txt.includes('swap') || txt.includes('start') || txt.includes('generate');
            });

            if (!startBtn) return 'NO_BUTTON';
            startBtn.click();
            return 'STARTED';
          })();
        """;

        final dynamic stepResult = await _webController!.evaluateJavascript(source: injectUploadAndClickJs);

        if (stepResult != 'STARTED') {
          setState(() {
            _targets[i].status = ItemStatus.error;
            _statusLog = 'Lỗi giao diện web ($stepResult) ở ảnh ${i + 1}';
          });
          continue;
        }

        setState(() => _statusLog = 'AI đang tạo ảnh ${i + 1} (chờ tối đa 45s)...');

        String? resultImgUrl;
        for (int sec = 0; sec < 45; sec++) {
          await Future.delayed(const Duration(seconds: 1));
          final dynamic urlFound = await _webController!.evaluateJavascript(source: """
            (function() {
              const imgs = Array.from(document.querySelectorAll('img'));
              for (let img of imgs) {
                const src = img.src || '';
                if ((src.startsWith('blob:') || src.includes('result') || src.includes('output') || src.includes('swap')) 
                    && img.naturalWidth > 200) {
                  return src;
                }
              }
              return null;
            })();
          """);

          if (urlFound != null && urlFound.toString().startsWith('http')) {
            resultImgUrl = urlFound.toString();
            break;
          }
        }

        if (resultImgUrl != null) {
          final response = await http.get(Uri.parse(resultImgUrl));
          if (response.statusCode == 200) {
            await _saveImageToGallery(response.bodyBytes, i + 1);
            setState(() {
              _targets[i].resultBytes = response.bodyBytes;
              _targets[i].status = ItemStatus.done;
              _completedCount++;
              _statusLog = 'Đã lưu ảnh ${i + 1} vào Pictures/AIFaceSwap_Auto!';
            });
          } else {
            setState(() => _targets[i].status = ItemStatus.error);
          }
        } else {
          setState(() {
            _targets[i].status = ItemStatus.error;
            _statusLog = 'Quá thời gian hoặc hết lượt miễn phí ở ảnh ${i + 1}';
          });
        }
      } catch (e) {
        setState(() => _targets[i].status = ItemStatus.error);
      }
    }

    setState(() {
      _isRunning = false;
      _statusLog = 'Hoàn tất $_completedCount/${_targets.length} ảnh';
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('FaceSwap Auto 20', style: TextStyle(fontWeight: FontWeight.bold)),
        backgroundColor: Colors.transparent,
        elevation: 0,
        actions: [
          IconButton(
            icon: Icon(_showWebDebug ? Icons.visibility_off : Icons.web),
            tooltip: 'Xem trang web chạy ngầm',
            onPressed: () => setState(() => _showWebDebug = !_showWebDebug),
          ),
        ],
      ),
      body: Stack(
        children: [
          Opacity(
            opacity: _showWebDebug ? 1.0 : 0.01,
            child: IgnorePointer(
              ignoring: !_showWebDebug,
              child: InAppWebView(
                initialUrlRequest: URLRequest(url: WebUri('https://aifaceswap.io/')),
                initialSettings: InAppWebViewSettings(
                  javaScriptEnabled: true,
                  domStorageEnabled: true,
                  userAgent:
                      'Mozilla/5.0 (Linux; Android 13; Pixel 7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36',
                ),
                onWebViewCreated: (controller) => _webController = controller,
              ),
            ),
          ),
          if (!_showWebDebug)
            Container(
              color: const Color(0xFF0F1115),
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  GestureDetector(
                    onTap: _pickSourceFace,
                    child: Container(
                      height: 120,
                      decoration: BoxDecoration(
                        color: const Color(0xFF1A1D24),
                        borderRadius: BorderRadius.circular(16),
                        border: Border.all(color: Colors.white12),
                      ),
                      child: _sourceFace == null
                          ? const Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                Icon(Icons.face, size: 36, color: Color(0xFF6C5CE7)),
                                SizedBox(height: 8),
                                Text('1. Chọn ảnh khuôn mặt gốc', style: TextStyle(fontWeight: FontWeight.w600)),
                              ],
                            )
                          : Row(
                              children: [
                                ClipRRect(
                                  borderRadius: const BorderRadius.horizontal(left: Radius.circular(16)),
                                  child: Image.file(_sourceFace!, width: 120, height: 120, fit: BoxFit.cover),
                                ),
                                const SizedBox(width: 16),
                                const Expanded(
                                  child: Text('Đã chọn khuôn mặt gốc\n(Chạm để đổi ảnh)',
                                      style: TextStyle(color: Colors.white70)),
                                ),
                              ],
                            ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text('2. Danh sách ảnh (${_targets.length}/20)',
                          style: const TextStyle(fontWeight: FontWeight.w600)),
                      TextButton.icon(
                        onPressed: _isRunning ? null : _pickTargets,
                        icon: const Icon(Icons.photo_library),
                        label: const Text('Chọn 20 ảnh'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Expanded(
                    child: _targets.isEmpty
                        ? Container(
                            decoration: BoxDecoration(
                              color: const Color(0xFF1A1D24),
                              borderRadius: BorderRadius.circular(16),
                            ),
                            child: const Center(
                              child: Text('Chưa chọn ảnh nào', style: TextStyle(color: Colors.white38)),
                            ),
                          )
                        : GridView.builder(
                            gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                              crossAxisCount: 4,
                              crossAxisSpacing: 8,
                              mainAxisSpacing: 8,
                            ),
                            itemCount: _targets.length,
                            itemBuilder: (context, index) {
                              final item = _targets[index];
                              return ClipRRect(
                                borderRadius: BorderRadius.circular(10),
                                child: Stack(
                                  fit: StackFit.expand,
                                  children: [
                                    item.resultBytes != null
                                        ? Image.memory(item.resultBytes!, fit: BoxFit.cover)
                                        : Image.file(item.file, fit: BoxFit.cover),
                                    Container(
                                      color: Colors.black38,
                                      child: Center(child: _statusIcon(item.status)),
                                    ),
                                  ],
                                ),
                              );
                            },
                          ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    _statusLog,
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white70, fontSize: 13),
                  ),
                  const SizedBox(height: 10),
                  SizedBox(
                    height: 52,
                    child: ElevatedButton(
                      onPressed: (_sourceFace != null && _targets.isNotEmpty)
                          ? () {
                              if (_isRunning) {
                                setState(() => _isRunning = false);
                              } else {
                                _startBatchAutomation();
                              }
                            }
                          : null,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: _isRunning ? Colors.redAccent : const Color(0xFF6C5CE7),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                      ),
                      child: Text(
                        _isRunning
                            ? 'Dừng lại ($_completedCount/${_targets.length})'
                            : 'Chạy tự động ${_targets.length} ảnh',
                        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Colors.white),
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _statusIcon(ItemStatus status) {
    switch (status) {
      case ItemStatus.waiting:
        return const Icon(Icons.schedule, color: Colors.white70, size: 22);
      case ItemStatus.processing:
        return const SizedBox(
          width: 22,
          height: 22,
          child: CircularProgressIndicator(strokeWidth: 2.5, color: Colors.white),
        );
      case ItemStatus.done:
        return const Icon(Icons.check_circle, color: Colors.greenAccent, size: 26);
      case ItemStatus.error:
        return const Icon(Icons.error_outline, color: Colors.redAccent, size: 26);
    }
  }
}
