# Kindle 样本

全部由本目录的 `make_samples.py` 现编文字、现画色块，再用 calibre 7.6.0 转出（独立于本仓实现的写入方，用来核对
读取方有没有把格式理解错）。不含任何真实出版物。

    python3 make_samples.py <目录>          # 写出 novel.epub / comic.epub
    ebook-convert novel.epub novel_kf7.mobi   --mobi-file-type old  --no-inline-toc --disable-font-rescaling
    ebook-convert novel.epub novel_joint.mobi --mobi-file-type both --no-inline-toc --disable-font-rescaling
    ebook-convert novel.epub novel_kf8.azw3   --no-inline-toc
    # comic_* 同理

calibre 写不出的几样（HUFF/CDIC 压缩、加密标志、点按放大的重复页图、损坏的文件）由
`src/kindle/tests.rs` 现造。
