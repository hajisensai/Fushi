import 'dart:convert';

/// 一页空白 A6 的最小合法 PDF（xref 偏移按实际字节算，PDFium 不用走修复路径）。
List<int> minimalOnePagePdf() {
  const List<String> objects = <String>[
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 298 420] >>',
  ];
  final StringBuffer out = StringBuffer('%PDF-1.4\n');
  final List<int> offsets = <int>[];
  for (int i = 0; i < objects.length; i++) {
    offsets.add(ascii.encode(out.toString()).length);
    out.write('${i + 1} 0 obj\n${objects[i]}\nendobj\n');
  }
  final int xref = ascii.encode(out.toString()).length;
  out
    ..write('xref\n0 ${objects.length + 1}\n')
    ..write('0000000000 65535 f \n');
  for (final int offset in offsets) {
    out.write('${offset.toString().padLeft(10, '0')} 00000 n \n');
  }
  out.write(
    'trailer\n<< /Size ${objects.length + 1} /Root 1 0 R >>\n'
    'startxref\n$xref\n%%EOF\n',
  );
  return ascii.encode(out.toString());
}

/// [minimalOnePagePdf] 加上打开口令（RC4-128，口令 `fushi`；pypdf 生成）。
List<int> encryptedOnePagePdf() => base64.decode(
  'JVBERi0xLjQKJeLjz9MKMSAwIG9iago8PAovUHJvZHVjZXIgPDNmMGQ3OWNkZDE+Cj4+CmVuZG'
  '9iagoyIDAgb2JqCjw8Ci9UeXBlIC9QYWdlcwovQ291bnQgMQovS2lkcyBbIDQgMCBSIF0KPj4K'
  'ZW5kb2JqCjMgMCBvYmoKPDwKL1R5cGUgL0NhdGFsb2cKL1BhZ2VzIDIgMCBSCi9PdXRsaW5lcy'
  'A1IDAgUgo+PgplbmRvYmoKNCAwIG9iago8PAovVHlwZSAvUGFnZQovTWVkaWFCb3ggWyAwIDAg'
  'Mjk4IDQyMCBdCi9QYXJlbnQgMiAwIFIKPj4KZW5kb2JqCjUgMCBvYmoKPDwKPj4KZW5kb2JqCj'
  'YgMCBvYmoKPDwKL1YgMgovUiAzCi9MZW5ndGggMTI4Ci9QIDQyOTQ5NjcyOTIKL0ZpbHRlciAv'
  'U3RhbmRhcmQKL08gPGU1ZWQ0YjZmYzk1NjZkMGNmZWRjMzE0YjI2ZmQ1ZTM0YTZkNWI3ZTdiNz'
  'Y2MDE0NWI3YmUyMmI5MGZlYzQ4Nzc+Ci9VIDxjYjljODYwNmNkODc5NTEzODU2YWY2MmI2NmIz'
  'YzE0ZjI4YmY0ZTVlNGU3NThhNDE2NDAwNGU1NmZmZmEwMTA4Pgo+PgplbmRvYmoKeHJlZgowID'
  'cKMDAwMDAwMDAwMCA2NTUzNSBmIAowMDAwMDAwMDE1IDAwMDAwIG4gCjAwMDAwMDAwNTkgMDAw'
  'MDAgbiAKMDAwMDAwMDExOCAwMDAwMCBuIAowMDAwMDAwMTgzIDAwMDAwIG4gCjAwMDAwMDAyNT'
  'YgMDAwMDAgbiAKMDAwMDAwMDI3NyAwMDAwMCBuIAp0cmFpbGVyCjw8Ci9TaXplIDcKL1Jvb3Qg'
  'MyAwIFIKL0luZm8gMSAwIFIKL0lEIFsgPDMzMzYzNzM3NjQ2MTM4MzIzNDMxNjM2NjM0NjMzOD'
  'YxMzMzMjM2MzMzMzMwMzk2NTMzNjYzMDM2NjUzMTY2MzA+IDwzMzM2MzczNzY0NjEzODMyMzQz'
  'MTYzNjYzNDYzMzg2MTMzMzIzNjMzMzMzMDM5NjUzMzY2MzAzNjY1MzE2NjMwPiBdCi9FbmNyeX'
  'B0IDYgMCBSCj4+CnN0YXJ0eHJlZgo0OTIKJSVFT0YK',
);
