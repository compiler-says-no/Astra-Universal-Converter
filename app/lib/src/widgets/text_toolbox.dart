import 'package:converter_core/converter_core.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../theme.dart';
import '../ui_helpers.dart';
import 'common.dart';

class _ToolDef {
  const _ToolDef(this.id, this.category, this.name, this.description, this.actions);

  final String id;
  final String category;
  final String name;
  final String description;
  final List<String> actions;
}

const List<String> _categories = ['转码', '文本', '哈希', '加密', '进阶'];

const List<_ToolDef> _tools = [
  // 转码
  _ToolDef('base64', '转码', 'Base64 编解码', '标准 / URL-safe Base64，支持去掉填充与每 76 字符换行。', ['编码', '解码']),
  _ToolDef('base32', '转码', 'Base32 编解码', 'RFC 4648 Base32（大写字母 + 数字 2-7），常用于 TOTP 密钥等。', ['编码', '解码']),
  _ToolDef('hex', '转码', 'Hex 十六进制', '文本（UTF-8）与十六进制字节串互转。', ['编码', '解码']),
  _ToolDef('url', '转码', 'URL 百分号编码', '中文、空格与特殊字符和 %xx 互转。', ['编码', '解码']),
  _ToolDef('html', '转码', 'HTML 实体', '&lt; &amp; 等命名实体与 &#x...; 数字实体互转。', ['编码', '解码']),
  _ToolDef('unicode', '转码', 'Unicode 转义', r'中文与 \uXXXX / \u{...} 转义序列互转。', ['转义', '反转义']),
  _ToolDef('qp', '转码', 'Quoted-printable', '邮件正文常见的 QP 编码与解码，自动软换行。', ['编码', '解码']),
  _ToolDef('caesar', '转码', 'ROT13 / 凯撒移位', '英文字母按位移加密或解密，默认位移 13（ROT13）。', ['加密', '解密']),
  // 文本
  _ToolDef('detect', '文本', '自动识别编码', '分析粘贴文本的编码特征；也可输入 Base64 / Hex 字节判断原始编码。', ['识别']),
  _ToolDef('mojibake', '文本', '乱码修复', '还原「UTF-8 被当 Latin-1 / Windows-1252 / GBK 读取」等常见错码。', ['修复']),
  _ToolDef('fullwidth', '文本', '全角 ↔ 半角', '全角英数、标点、全角空格与半角字符互转。', ['转半角', '转全角']),
  _ToolDef('textcase', '文本', '大小写转换', '把所有字母转成全大写、全小写，或每个单词首字母大写。', ['转换']),
  // 哈希
  _ToolDef('hash', '哈希', 'MD5 / SHA 哈希', '计算文本或文件（UTF-8）的 MD5、SHA-1、SHA-256、SHA-512 校验值。', ['计算']),
  _ToolDef('hmac', '哈希', 'HMAC-SHA256', '带密钥的消息认证码，常用于接口签名与 webhook 校验。', ['计算']),
  _ToolDef('crc32', '哈希', 'CRC32 校验', 'IEEE CRC32 校验值，输出 8 位十六进制。', ['计算']),
  // 加密
  _ToolDef('aesgcm', '加密', 'AES-256-GCM', '口令加密：PBKDF2-HMAC-SHA256 派生密钥，带认证标签防篡改，推荐默认使用。', ['加密', '解密']),
  _ToolDef('aescbc', '加密', 'AES-CBC', '显式密钥 + IV，PKCS7 填充，输出标准 Base64 密文，可与其他工具互通。', ['加密', '解密']),
  _ToolDef('chacha', '加密', 'ChaCha20-Poly1305', '现代认证加密：口令派生密钥，随机盐与 nonce 打包在密文里。', ['加密', '解密']),
  _ToolDef('sm4', '加密', 'SM4-CBC（国密）', 'GB/T 32907 SM4 分组密码，CBC + PKCS7，密钥与 IV 均为 16 字节。', ['加密', '解密']),
  // 进阶
  _ToolDef('rsa', '进阶', 'RSA 加解密 / 签名', 'PEM 密钥导入：OAEP-SHA256 加解密，PSS-SHA256 签名验签。', ['公钥加密', '私钥解密', '私钥签名', '公钥验签']),
  _ToolDef('jwt', '进阶', 'JWT 解码查看', '解析 Header 与 Payload，仅展示签名，不做签名校验。', ['解析']),
  _ToolDef('uuid', '进阶', 'UUID / 随机密码', '生成 3 个 UUID v4 与 3 个高强度随机密码（使用系统安全随机源）。', ['生成']),
];

class TextToolbox extends StatefulWidget {
  const TextToolbox({super.key});

  @override
  State<TextToolbox> createState() => _TextToolboxState();
}

class _TextToolboxState extends State<TextToolbox> {
  String _category = '转码';
  String _tool = 'base64';

  final TextEditingController _input = TextEditingController();
  final TextEditingController _secret = TextEditingController();
  final TextEditingController _secret2 = TextEditingController();
  final TextEditingController _pem = TextEditingController();
  final TextEditingController _shift = TextEditingController(text: '13');

  String _option = '';
  bool _flagA = false;
  bool _flagB = true;
  bool _flagC = false;
  bool _obscure = true;

  String _output = '';
  String? _error;
  String? _note;

  @override
  void initState() {
    super.initState();
    _option = _defaultOption(_tool);
    _flagB = true;
  }

  @override
  void dispose() {
    _input.dispose();
    _secret.dispose();
    _secret2.dispose();
    _pem.dispose();
    _shift.dispose();
    super.dispose();
  }

  _ToolDef get _def => _tools.firstWhere((t) => t.id == _tool);

  String _defaultOption(String id) {
    switch (id) {
      case 'url':
        return 'component';
      case 'detect':
        return 'text';
      case 'textcase':
        return 'upper';
      case 'hash':
        return 'SHA-256';
      case 'uuid':
        return '20';
      default:
        return '';
    }
  }

  void _selectTool(String id) {
    setState(() {
      _tool = id;
      _option = _defaultOption(id);
      _flagA = false;
      _flagB = true;
      _flagC = false;
      _output = '';
      _note = null;
      _error = null;
      _secret.clear();
      _secret2.clear();
      _pem.clear();
    });
  }

  String? get _secretLabel {
    switch (_tool) {
      case 'aesgcm':
      case 'chacha':
        return '口令（用于 PBKDF2-SHA256 派生密钥）';
      case 'aescbc':
        return '密钥（16/24/32 字节；或 hex: 开头的十六进制）';
      case 'sm4':
        return 'SM4 密钥（16 字节；或 hex: 开头的十六进制）';
      case 'hmac':
        return 'HMAC 密钥';
      case 'rsa':
        return '签名（Base64，仅「公钥验签」需要）';
      default:
        return null;
    }
  }

  String? get _secret2Label {
    switch (_tool) {
      case 'aescbc':
        return 'IV（16 字节；或 hex: 开头的十六进制）';
      case 'sm4':
        return 'IV（16 字节；或 hex: 开头的十六进制）';
      default:
        return null;
    }
  }

  bool get _secretIsPassword => _tool == 'aesgcm' || _tool == 'chacha';

  String get _inputHint {
    switch (_tool) {
      case 'rsa':
        return '公钥加密 / 私钥签名：输入消息明文\n私钥解密：输入 Base64 密文\n公钥验签：输入消息原文';
      case 'jwt':
        return '粘贴 JWT：header.payload.signature';
      case 'uuid':
        return '无需输入，直接点击「生成」';
      case 'hash':
        return '输入要计算哈希的文本（或点下方按钮选择文件）';
      case 'detect':
        return _option == 'text' ? '粘贴需要分析编码特征的文本…' : '粘贴 Base64 或 Hex 字节内容…';
      default:
        return '在这里粘贴要处理的文本…';
    }
  }

  Future<void> _run(String action) async {
    final input = _input.text;
    try {
      String output;
      String? note;
      final needsInput = _tool != 'uuid' && _tool != 'hash' && _tool != 'detect';
      if (needsInput && input.isEmpty) {
        throw const FormatException('请先输入要处理的文本。');
      }
      switch (_tool) {
        case 'base64':
          if (action == '编码') {
            output = TextCodecs.base64EncodeText(
              input,
              urlSafe: _flagA,
              padding: _flagB,
              wrap: _flagC,
            );
          } else {
            output = TextCodecs.base64DecodeText(input);
          }
        case 'base32':
          if (action == '编码') {
            output = TextCodecs.base32EncodeText(input);
          } else {
            output = TextCodecs.base32DecodeText(input);
          }
        case 'hex':
          if (action == '编码') {
            output = TextCodecs.hexEncodeText(input);
          } else {
            output = TextCodecs.hexDecodeText(input);
          }
        case 'url':
          final componentOnly = _option == 'component';
          if (action == '编码') {
            output = TextCodecs.urlEncodeText(input, componentOnly: componentOnly);
          } else {
            output = TextCodecs.urlDecodeText(input, componentOnly: componentOnly);
          }
        case 'html':
          if (action == '编码') {
            output = TextCodecs.htmlEncodeText(input, encodeNonAscii: _flagA);
          } else {
            output = TextCodecs.htmlDecodeText(input);
          }
        case 'unicode':
          if (action == '转义') {
            output = TextCodecs.unicodeEscape(input);
          } else {
            output = TextCodecs.unicodeUnescape(input);
          }
        case 'qp':
          if (action == '编码') {
            output = TextCodecs.quotedPrintableEncode(input);
          } else {
            output = TextCodecs.quotedPrintableDecode(input);
          }
        case 'caesar':
          final shift = int.tryParse(_shift.text.trim());
          if (shift == null) {
            throw const FormatException('位移请输入整数（例如 13）。');
          }
          output = TextCodecs.caesar(input, shift, decrypt: action == '解密');
        case 'detect':
          if (_option == 'text') {
            output = TextCodecs.detectTextEncodingReport(input);
          } else {
            final bytes = _option == 'base64'
                ? TextCodecs.base64DecodeBytes(input)
                : TextCodecs.hexDecodeBytes(input);
            output = TextCodecs.detectBytesReport(bytes);
          }
        case 'mojibake':
          final result = TextCodecs.fixMojibake(input);
          output = result.text;
          note = result.note;
        case 'fullwidth':
          output = action == '转半角'
              ? TextCodecs.toHalfwidth(input)
              : TextCodecs.toFullwidth(input);
        case 'textcase':
          output = TextCodecs.changeCase(input, _option);
        case 'hash':
          output = TextHashes.hashText(input, _option);
        case 'hmac':
          output = TextHashes.hmacSha256Text(input, _secret.text);
        case 'crc32':
          output = TextHashes.crc32Text(input);
        case 'aesgcm':
          output = action == '加密'
              ? TextCrypto.aesGcmEncrypt(input, _secret.text)
              : TextCrypto.aesGcmDecrypt(input, _secret.text);
        case 'aescbc':
          output = action == '加密'
              ? TextCrypto.aesCbcEncrypt(input, _secret.text, _secret2.text)
              : TextCrypto.aesCbcDecrypt(input, _secret.text, _secret2.text);
        case 'chacha':
          output = action == '加密'
              ? TextCrypto.chachaEncrypt(input, _secret.text)
              : TextCrypto.chachaDecrypt(input, _secret.text);
        case 'sm4':
          output = action == '加密'
              ? TextCrypto.sm4CbcEncrypt(input, _secret.text, _secret2.text)
              : TextCrypto.sm4CbcDecrypt(input, _secret.text, _secret2.text);
        case 'rsa':
          final pem = _pem.text;
          switch (action) {
            case '公钥加密':
              output = TextCrypto.rsaEncrypt(pem, input);
            case '私钥解密':
              output = TextCrypto.rsaDecrypt(pem, input);
            case '私钥签名':
              output = TextCrypto.rsaSign(pem, input);
            case '公钥验签':
              final ok = TextCrypto.rsaVerify(pem, input, _secret.text);
              output = ok ? '签名有效 ✓' : '签名无效 ✗（消息、签名或公钥不匹配）';
            default:
              throw FormatException('不支持的操作：$action');
          }
        case 'jwt':
          output = TextCodecs.jwtDecode(input);
        case 'uuid':
          output = TextCodecs.generateCredentials(passwordLength: int.parse(_option));
        default:
          throw FormatException('不支持的工具：$_tool');
      }
      if (!mounted) return;
      setState(() {
        _output = output;
        _note = note;
        _error = null;
      });
    } on FormatException catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error.message;
        _output = '';
        _note = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = '$error';
        _output = '';
        _note = null;
      });
    }
  }

  Future<void> _hashFile() async {
    try {
      final file = await FilePicker.pickFile(
        dialogTitle: '选择要计算哈希的文件',
        type: FileType.any,
      );
      if (file == null) return;
      final bytes = await file.readAsBytes();
      final digest = TextHashes.hashBytes(bytes, _option);
      if (!mounted) return;
      setState(() {
        _output = digest;
        _note = '文件：${file.name}（${formatBytes(bytes.length)}） · ${_option.isEmpty ? 'SHA-256' : _option}';
        _error = null;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _error = '$error');
    }
  }

  Future<void> _copyOutput() async {
    if (_output.isEmpty) return;
    await Clipboard.setData(ClipboardData(text: _output));
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      const SnackBar(content: Text('已复制到剪贴板'), duration: Duration(seconds: 1)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final toolsInCategory = _tools.where((t) => t.category == _category).toList();
    final secretLabel = _secretLabel;
    final secret2Label = _secret2Label;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final category in _categories)
              ChoiceChip(
                key: ValueKey('toolbox-cat-$category'),
                label: Text(category),
                selected: _category == category,
                onSelected: (_) {
                  setState(() {
                    _category = category;
                    final first = _tools.firstWhere((t) => t.category == category);
                    _tool = first.id;
                    _option = _defaultOption(first.id);
                    _flagA = false;
                    _flagB = true;
                    _flagC = false;
                    _output = '';
                    _note = null;
                    _error = null;
                    _secret.clear();
                    _secret2.clear();
                    _pem.clear();
                  });
                },
              ),
          ],
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final tool in toolsInCategory)
              ChoiceChip(
                key: ValueKey('toolbox-tool-${tool.id}'),
                label: Text(tool.name),
                selected: _tool == tool.id,
                onSelected: (_) => _selectTool(tool.id),
              ),
          ],
        ),
        const SizedBox(height: 16),
        AppCard(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(_def.name, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
              const SizedBox(height: 4),
              Text(
                _def.description,
                style: TextStyle(fontSize: 12.5, height: 1.55, color: AppColors.textSecondary),
              ),
              if (_buildOptions() != null) ...[
                const SizedBox(height: 14),
                _buildOptions()!,
              ],
              if (_tool == 'rsa') ...[
                const SizedBox(height: 14),
                TextField(
                  key: const ValueKey('toolbox-pem'),
                  controller: _pem,
                  minLines: 4,
                  maxLines: 8,
                  style: const TextStyle(fontSize: 12, fontFamily: 'Menlo', height: 1.5),
                  decoration: const InputDecoration(
                    labelText: 'PEM 密钥（公钥或私钥，按操作选择）',
                    hintText: '-----BEGIN PUBLIC KEY-----\n...\n-----END PUBLIC KEY-----',
                    alignLabelWithHint: true,
                  ),
                ),
              ],
              if (secretLabel != null) ...[
                const SizedBox(height: 12),
                TextField(
                  key: const ValueKey('toolbox-secret'),
                  controller: _secret,
                  obscureText: _secretIsPassword && _obscure,
                  decoration: InputDecoration(
                    labelText: secretLabel,
                    suffixIcon: _secretIsPassword
                        ? IconButton(
                            tooltip: _obscure ? '显示口令' : '隐藏口令',
                            icon: Icon(_obscure ? Icons.visibility_rounded : Icons.visibility_off_rounded, size: 19),
                            onPressed: () => setState(() => _obscure = !_obscure),
                          )
                        : null,
                  ),
                ),
              ],
              if (secret2Label != null) ...[
                const SizedBox(height: 12),
                TextField(
                  key: const ValueKey('toolbox-secret2'),
                  controller: _secret2,
                  decoration: InputDecoration(labelText: secret2Label),
                ),
              ],
              const SizedBox(height: 14),
              TextField(
                key: const ValueKey('toolbox-input'),
                controller: _input,
                minLines: 5,
                maxLines: 10,
                style: const TextStyle(fontSize: 13, height: 1.5),
                decoration: InputDecoration(
                  labelText: '输入文本',
                  hintText: _inputHint,
                  alignLabelWithHint: true,
                ),
              ),
              if (_tool == 'hash') ...[
                const SizedBox(height: 6),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton.icon(
                    onPressed: _hashFile,
                    icon: const Icon(Icons.attach_file_rounded, size: 18),
                    label: const Text('选择文件计算哈希'),
                  ),
                ),
              ],
              const SizedBox(height: 14),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  for (var i = 0; i < _def.actions.length; i++)
                    if (i == 0)
                      FilledButton(
                        key: ValueKey('toolbox-run-${_def.actions[i]}'),
                        onPressed: () => _run(_def.actions[i]),
                        child: Text(_def.actions[i]),
                      )
                    else
                      OutlinedButton(
                        key: ValueKey('toolbox-run-${_def.actions[i]}'),
                        onPressed: () => _run(_def.actions[i]),
                        child: Text(_def.actions[i]),
                      ),
                ],
              ),
            ],
          ),
        ),
        if (_error != null) ...[
          const SizedBox(height: 16),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              color: AppColors.dangerBg,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: AppColors.danger.withValues(alpha: 0.25)),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.error_outline_rounded, color: AppColors.danger, size: 20),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    _error!,
                    style: TextStyle(fontSize: 12.5, height: 1.55, color: AppColors.danger),
                  ),
                ),
              ],
            ),
          ),
        ],
        if (_output.isNotEmpty || _note != null) ...[
          const SizedBox(height: 16),
          AppCard(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: Text('结果', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700)),
                    ),
                    OutlinedButton.icon(
                      key: const ValueKey('toolbox-copy'),
                      onPressed: _output.isEmpty ? null : _copyOutput,
                      icon: const Icon(Icons.copy_rounded, size: 16),
                      label: const Text('复制'),
                    ),
                  ],
                ),
                if (_note != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    _note!,
                    style: TextStyle(fontSize: 12, height: 1.5, color: AppColors.textSecondary),
                  ),
                ],
                const SizedBox(height: 12),
                Container(
                  width: double.infinity,
                  constraints: const BoxConstraints(maxHeight: 280),
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: AppColors.background,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: SingleChildScrollView(
                    child: SelectableText(
                      _output.isEmpty ? '（空）' : _output,
                      key: const ValueKey('toolbox-output'),
                      style: const TextStyle(fontSize: 12.5, height: 1.6, fontFamily: 'Menlo'),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget? _buildOptions() {
    switch (_tool) {
      case 'base64':
        return Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            FilterChip(
              label: const Text('URL-safe（- _）'),
              selected: _flagA,
              onSelected: (v) => setState(() => _flagA = v),
            ),
            FilterChip(
              label: const Text('保留 = 填充'),
              selected: _flagB,
              onSelected: (v) => setState(() => _flagB = v),
            ),
            FilterChip(
              label: const Text('每 76 字符换行'),
              selected: _flagC,
              onSelected: (v) => setState(() => _flagC = v),
            ),
          ],
        );
      case 'url':
        return _dropdown('编码方式', _option, const {
          'component': '按组件编码（空格 → %20，推荐）',
          'full': '完整 URL（保留 : / ? # & = 等）',
        });
      case 'html':
        return Wrap(
          spacing: 8,
          children: [
            FilterChip(
              label: const Text('非 ASCII 字符转数字实体'),
              selected: _flagA,
              onSelected: (v) => setState(() => _flagA = v),
            ),
          ],
        );
      case 'caesar':
        return Row(
          children: [
            SizedBox(
              width: 120,
              child: TextField(
                key: const ValueKey('toolbox-shift'),
                controller: _shift,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: '位移（1-25）', isDense: true),
              ),
            ),
            const SizedBox(width: 10),
            Text('默认 13 即 ROT13', style: TextStyle(fontSize: 12, color: AppColors.textSecondary)),
          ],
        );
      case 'detect':
        return _dropdown('输入类型', _option, const {
          'text': '粘贴的文本',
          'base64': 'Base64 字节',
          'hex': 'Hex 字节',
        });
      case 'textcase':
        return _dropdown('转换方式', _option, const {
          'upper': '全部大写',
          'lower': '全部小写',
          'title': '每个单词首字母大写',
        });
      case 'hash':
        return _dropdown('哈希算法', _option, {
          for (final algorithm in TextHashes.algorithms) algorithm: algorithm,
        });
      case 'uuid':
        return _dropdown('随机密码长度', _option, const {
          '12': '12 位',
          '16': '16 位',
          '20': '20 位（推荐）',
          '24': '24 位',
          '32': '32 位',
        });
      default:
        return null;
    }
  }

  Widget _dropdown(String label, String value, Map<String, String> options) {
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 420),
      child: DropdownButtonFormField<String>(
        key: ValueKey('$label-$value'),
        initialValue: value,
        isExpanded: true,
        decoration: InputDecoration(labelText: label, isDense: true),
        items: options.entries
            .map((entry) => DropdownMenuItem(value: entry.key, child: Text(entry.value)))
            .toList(),
        onChanged: (v) {
          if (v != null) setState(() => _option = v);
        },
      ),
    );
  }
}