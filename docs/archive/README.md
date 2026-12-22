# 归档

这里的文档描述的是当时的代码，很多文件名、类名和做法已经不存在，**不能当作现状或规则引用**。查「当初为什么这么做」时才看。

目录沿用原位置：`specs/`、`plans/`、`reviews/` 来自 `docs/` 下同名目录，`superpowers/` 来自 `docs/superpowers/`，
`superpowers-app/` 与 `reviews-app/` 来自 `fushi/docs/`。

## 什么时候归档

两条都满足才搬：

1. 写成超过半年，或者所描述的子系统已经重写 / 删除。
2. 没有代码、测试、workflow 或脚本按路径引用它。还被引用的留在原处。

用 `git mv` 搬，并同时改掉其他文档指向它的链接。`docs/BUGS.md` 是生成物，不用改，合并后由 CI 重建。
