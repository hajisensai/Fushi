"""渲染切块的帧边界。只用标准库，CI 里能直接测。"""


def bounds(starts, total):
    """各段起始帧 → 每段切成约 2 秒的小块 [(起, 止), …]。

    除了片尾，边界全取偶数：草稿隔帧渲，奇数长度的块会多出一帧，画面就越走越慢、跟声音对不上。
    """
    out = []
    for i, a in enumerate(starts):
        z = starts[i + 1] if i + 1 < len(starts) else total
        n = max(1, round((z - a) / 120))
        cut = [(a + (z - a) * j // n) // 2 * 2 for j in range(n)] + [z // 2 * 2 if z < total else z]
        out.append([(cut[j], cut[j + 1]) for j in range(n)])
    return out
