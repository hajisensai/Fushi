# 角色声音 LoRA 训练流程（从素材到声音包）

有声书 / 有声漫画制作里「声音从哪来」这一段：把一个角色的干净台词训练成 Irodori-TTS v4-Large 上的 LoRA，再作为**声音包**加进 app。拿声音做成书的部分见 [TTS 管线](../specs/2026-10-11-tts-pipeline.md)与[漫画有声模式](../specs/2026-11-17-manga-audio-mode-design.md)。

- 训练**全部在 app 外**完成，app 没有训练功能，也不附带任何声音；app 只读训练产物（adapter 目录 + 参考音频）。
- 工具、权重和数据都在所有者本机的 `D:\APP\irodori`，**不在本仓库**。脚本、配置和 `train.py` 补丁由该目录自己的 git 仓库管理，已备份到所有者的 GitHub 私有库（权重和数据不进库，要另行备份），重建步骤见它的 `README.md`。路线 B 和单次评测的脚本在 `prep/scripts/`；路线 A 的整理、批量队列和初筛打分在 `prep/batch_20261219/`，是写死了路径的一次性脚本原样存档，当参考用，规则以本文为准。
- 只用有权使用的录音，来源的署名、发布和使用条款随声库一起存。素材、权重、试听都不进本仓库。
- 数字来自 2026-11-16～12-21 在一块 RTX 5090（32 GB）上的几轮训练，写明「经验值」的没有做过对照实验。

## 0. 先判断要不要训练

Irodori 是零样本克隆模型，不训练、只给参考音频就能用。训练前先拿「底模 + 参考音频」当基线：

| 干净单人台词 | 做法 |
|---|---|
| 约 1 分钟 | 不训练，只当参考音频用（短样本反复训练容易只会复读原句） |
| 2～3 分钟 | 可以试训，步数上限降到 450、学习率降到 `7e-5`，从第 75 步开始比较 |
| 3～7 分钟 | 可以试训 1050 步，重点比较 150、300 步这些早期检查点，防过拟合 |
| 7 分钟以上且 75 条以上 | 正常训练（1050 步） |
| 20 分钟以上且 200 条以上 | 素材充足 |

不要指望 LoRA 一定更好。11 月用约 25 分钟素材的一轮，WavLM 声纹相似度底模 0.926、LoRA 最好 0.950，字错率 4.8% 对 5.4%，样本 12 条，差距在噪声内；另一轮双角色 LoRA 的声纹与字错率也和底模基本持平。自动指标测不出语气和口癖，最后以听为准。

素材质量比数量重要：优先**本来就没有配乐的分句录音 + 对应脚本**，其次才是从正片里分离人声。同一演员的不同角色、同一角色的不同状态（音色差别明显的）分开训练，不要混成一套。

## 1. 环境

| 内容 | 位置（`D:\APP\irodori` 下） |
|---|---|
| 训练仓库 [Aratako/Irodori-TTS](https://github.com/Aratako/Irodori-TTS)（基线 `3822056`，`train.py` 有本地补丁） | `repo/`，自带 `.venv`（Python 3.10） |
| 底模 [Aratako/Irodori-TTS-v4-Large](https://huggingface.co/Aratako/Irodori-TTS-v4-Large)（约 13 GB，连 `tokenizer/` 一起下） | `models/v4-large/` |
| 数据处理环境（torch、audio-separator、silero-vad、speechbrain、transformers、scikit-learn、pysubs2） | `prep/.venv` |
| 数据处理与评测脚本 | `prep/scripts/` |
| 训练配置 | `configs/`，模板是 `batch_lora.yaml`（正常）和 `small_sample_lora.yaml`（小样本） |

两套环境分开：编码、训练、合成用 `repo/.venv`；分离、切句、识别、声纹用 `prep/.venv`。

`train.py` 的两处本地补丁（`patches/train.patch`），重新拉上游后要补回：

1. **用底模自带的 tokenizer 和文本编码器配置**：上游会去下载需要授权的 `google/t5gemma-2-1b-1b`；补丁让带 `--init-checkpoint` 的训练改读底模目录里的那份。
2. **低内存加载**（环境变量 `IRODORI_LOW_HOST_MEM=1`）：上游加载时同时占着文件映射、CPU 权重和 CPU 模型（26 GB 以上提交内存），Windows 内存紧张时报「页面文件太小」（os error 1455）或直接段错误。补丁用内存映射直读权重、直接在显卡上建模型，并把冻结的底模放成 bf16，只有 LoRA 参数保持 fp32。

## 2. 准备素材

最终要得到：一个角色一个目录，里面是逐句 WAV 和 `metadata.csv`（列 `file_name,text,speaker`），另有不参与训练的 `heldout.csv`。

### 路线 A：已有分句录音和脚本（首选）

逐句过下面的硬条件，不合格就丢，不修补（12 月批量整理用的值）：

| 检查 | 条件 |
|---|---|
| 文本 | 含假名；去掉标点后不少于 6 字；没有占位符、拉丁字母、括号注释；分词后不超过 60 个 token（训练上限 64） |
| 音频 | 44.1 / 48 kHz；1.8～12 秒；峰值 0.035～0.999（碰到 1.0 视为削波） |
| 语速 | 每秒 2～11 字 |
| 首尾 | 裁掉多余静音；没有断头断尾；句中静音不超过约 1 秒 |
| 频谱 | 99.9% 能量滚降点不低于 6 kHz，高频不能明显缺失。只看采样率看不出电话滤镜和低码率转存 |
| 去重 | 音频哈希和规范化文本都不重复 |

### 路线 B：从带日文字幕的视频里切

```bash
cd /d/APP/irodori/prep
PY=.venv/Scripts/python.exe
$PY scripts/parse_captions.py <视频目录> <字幕输出>          # 字幕 → 逐句时间 + 说话人标签 / 颜色
$PY scripts/extract_audio.py <视频目录> <原始音频>           # 抽音轨，44.1 kHz 立体声
$PY scripts/separate.py <原始音频> <人声> <模型目录>          # BS-Roformer 分离人声
$PY scripts/build_candidates.py <字幕输出> <人声> <候选>     # 按字幕切句、VAD 裁边、声纹、识别
$PY scripts/extra_features.py <候选>                         # WavLM 声纹特征
$PY scripts/classify_speaker.py <候选> <角色标签> <字幕颜色或 ->  # 认人
$PY scripts/export_dataset.py <候选>/selected_<角色>.jsonl <候选>/clips <数据集> <说话人 id>
```

换片源时要改的地方：`parse_captions.py` 只认文件名含 `S01E##` 的 `*.ja.*` 字幕、输出 `E##`；`extract_audio.py` 只处理 `.mp4`，以文件名末尾的 `[...]` 作 id；`separate.py` 默认只处理 `E*.wav`（第四个参数可改）。**字幕、原始音频、人声三处的文件名主干必须一致**，否则后一步找不到文件。硬字幕视频用 `subtitle_track.py` 按版面和颜色取说话人。

分离后仍常残留鸟叫、翻动物品、音效和对手的应答，机器查不出来，必须听。标着「已去 BGM」的合集同样要听。

### 认人（两条路线都要做）

文件名和标签会错，同一个包里也会混进别人。

- **多个角色一起整理时**：算 ECAPA 声纹，每个角色取中心（去掉离中心最远的 20% 后重算）。一句保留的条件是与本角色相似度 ≥ 0.62，并且比最像的其他角色高出 ≥ 0.055。
- **从视频切句时**：单看 ECAPA 相似度分不开相近的声线，要用 `classify_speaker.py`——拿字幕标签当弱标注，在 ECAPA + WavLM 特征上训练「是不是这个角色」的分类器，默认取概率 ≥ 0.9。先看它打印的交叉验证 AUC（当时约 0.95），太低说明标签不可靠。

### 核对文本

用 `litagin/anime-whisper` 识别每一句，和脚本 / 字幕比对。**识别结果只用来筛选，训练文本用原脚本或字幕**：语气词、人名和汉字它们更准。

- 比较前统一 NFKC、去标点，再把汉字转成假名多比一次，取较高的一个。只比字面会误删「ニャ / にゃ」这类写法差异。
- 有脚本时相似度 ≥ 0.9 才留；字幕路线用 `export_dataset.py` 的 ≥ 0.7 且长度比 0.8～1.2。不一致多半是串进了别人的声音。
- 没有字幕文本时，用 `epub_corpus.py` + `book_align.py` 在原作里找对应句子校正汉字和标点，再用 `export_multi.py` 导出。里面的 `NAME_FIX` 是针对某部作品的误听表，换作品要改。
- 不需要风格标注（caption）。

### 留出集

训练前就分出去，约占 4%～6%、3～12 条，优先挑 2.7～7.6 秒、文本比对 ≥ 0.95 的句子，并让音高覆盖低、中、高。第一条同时当评测和交付的参考音频，所以要挑最干净、最像本人平常说话的一句。留出集和训练集按音频哈希与文本都不能重叠。

**训练前把留出集全听一遍，训练集至少抽听。** 几轮里听出来的问题：背景鸟叫、句尾混入别人的回应、断尾、男声。

## 3. 编码

```bash
cd /d/APP/irodori/repo
.venv/Scripts/python.exe -X utf8 ../prep/scripts/encode_manifest.py <数据集> <数据集>/manifest.jsonl <数据集>/latents
```

把音频编码成 DACVAE latent（响度统一到 -16 dB）。不用上游的 `prepare_manifest.py`，是因为它依赖 torchcodec，Windows 上缺 FFmpeg 动态库。编完核对 `manifest.jsonl` 行数等于 `metadata.csv` 的条数。

## 4. 训练

复制对应的模板配置，改 `manifest_path` 和 `output_dir`。**每个角色单独从底模训练一个 LoRA。**

| 参数 | 正常 | 小样本（2～3 分钟） |
|---|---|---|
| `lora_r` / `lora_alpha` | 16 / 32 | 同左 |
| `lora_target_modules` | `diffusion_full` | 同左 |
| `learning_rate` | `1e-4` | `7e-5` |
| `lr_scheduler` | `wsd`，warmup 40、stable 850 | warmup 40、stable 320 |
| `max_steps` / `save_every` | 1050 / 150 | 450 / 75 |
| `batch_size` | 3（独占显卡可到 16） | 2 |
| `gradient_accumulation_steps` | 1 | 1 |
| `ref_max_seconds` | 12 | 12 |
| `precision` | `bf16` | 同左 |
| `gradient_checkpointing` / `store_every` | `true` / 3 | 同左 |
| `valid_ratio` | 0（留出集已单独分好） | 0 |

```bash
cd /d/APP/irodori/repo
IRODORI_LOW_HOST_MEM=1 .venv/Scripts/python.exe -X utf8 train.py \
  --config <角色>/train.yaml --manifest <数据集>/manifest.jsonl \
  --output-dir ../runs/<批次>/<角色> \
  --init-checkpoint ../models/v4-large/model.safetensors > <日志> 2>&1
```

中断后加 `--resume <输出目录>/checkpoint_0000900` 续训；先确认该检查点里 `trainer_state.pt` 完整。

- **显存溢出不会报错，只会变慢。** Windows 驱动把放不下的部分搬到系统内存：GPU 利用率掉到约 10%、每步约 7 秒，就是溢出了。先降 `batch_size`、确认梯度检查点开着，再关掉占显存的桌面程序。
- **batch 不是越大越好。** 数据只有几百条时，batch 太大每轮更新次数就太少。batch 3 是为了和别的任务共用显卡，不是质量最优值。
- 1050 步实测约 45 分钟（batch 3，当时还有别的任务在用显卡）；批量时耗时随并行负载变化。
- **不要看训练 loss 选检查点**，它和听感对不上。所有检查点都留到评测结束。

### 批量训练

用一个队列逐个跑，同一时刻只有一个训练进程：

- 用文件锁防止起两个队列；启动时跳过已完成的角色，从最近一个完整检查点续训。
- 每一步开始前查可用提交内存：训练 20 GB、合成 17 GB、识别 11 GB，不够就等。
- 脚本不要取名 `queue.py`，会盖住 Python 标准库同名模块。

## 5. 评测和选检查点

### 机器初筛

对 300 / 600 / 900 / 1050 步（小样本用 75 / 150 / 300 / 450）各合成一遍：4～6 句**没在训练集里出现过**的台词，每句两个种子，共用同一段参考音频。参数固定为 40 步、文本引导 3.0、说话人引导 5.0。重训时把旧版本也放进来，用同样的句子、参考和种子对比；有余力再加底模（adapter 写 `none`）。

```bash
cd /d/APP/irodori/repo
IRODORI_SDPA_CUDNN=0 .venv/Scripts/python.exe -X utf8 ../prep/scripts/eval_generate.py \
  <cases.json> <refs.txt> <输出目录> base=none 300=<检查点目录> 1050=<检查点目录>
```

`IRODORI_SDPA_CUDNN=0` 必须带：cuDNN 每遇到新长度都要重建执行计划，约慢 4 倍。

一个检查点要**同时**满足才算过：

| 指标 | 平均 | 每一条 |
|---|---|---|
| ECAPA 声纹相似度（对留出集中心） | ≥ 0.63 | ≥ 0.44 |
| 识别文本相似度 | ≥ 0.925 | ≥ 0.76 |
| 削波采样占比 | — | < 0.1% |
| 时长 | — | 1.1～14 秒 |

过了的按 `0.55 × 声纹 + 0.45 × 文本` 排序，取最高的一个进入听审。算声纹中心时要排除当参考音频的那一条，否则分数偏高。

这些阈值只在同一套声纹模型和识别模型下有意义，换模型要重新定。`score_outputs.py` 是另一套打分（分类器概率 + 字错率），只适用于路线 B，两套分数不能混着比。

### 人工听审

机器初筛只负责淘汰，**没听过的不交付**。逐条听：音色像不像、句首有没有杂音或吞音、句尾有没有断掉或念错、问句有没有上扬。机器分数满分的版本也出现过把句尾「しようよ」念成「しようや」的。

不合格时按这个顺序处理，都比重训便宜：

1. 换随机种子，确认是单次偶发还是这个版本的问题；
2. 换参考音频，或改用两段参考（有一个角色靠这一步从 0.615 提到 0.689，过了线）；
3. 换别的检查点；
4. 仍不行就回去查素材；修不好就放弃这个声音。

最后一轮 58 项训练保留 57 套：1 套淘汰，1 套重训没胜过旧版、沿用旧版。最终选用的步数是 1050 步 21 套、600 步 13 套、900 步 9 套、300 步 8 套、150 步 6 套——**最后一步不一定最好，有的角色 150 步就够**。

以上验收的都是短句。长篇连续朗读的稳定性没有单独验收过。

## 6. 交付成声音包

一个角色一个目录：

```text
<角色>/
  adapter_model.safetensors    # 约 370 MB
  adapter_config.json
  config.json
  irodori_lora_metadata.json
  参考1.wav（参考2.wav …）      # 从留出集里选，顺序就是使用顺序
  来源与使用条款.txt
```

只从选中的检查点拷 `.json` 和 `.safetensors`，`trainer_state.pt` 只用于续训，不交付。

在 app 里：

1. 「本机 Irodori-TTS」页把模型选成 **v4 Large** 并下载。LoRA 是在 v4-Large 上训练的，不能用在 Small 上。
2. 同一页进入「声音包」→「添加声音包」，填角色名，「LoRA adapter 目录」选上面的目录。
3. 「添加参考音频组」，按顺序加入参考音频。第一组是默认组。
4. 采样参数用默认值（40 步、文本引导 3.0、说话人引导 5.0、种子 0），与评测时一致。
   第 2～4 步也可以用命令行：`fushi_cli voice-pack add <角色名> --adapter <目录> --group <组名>=<音频>`。
5. 到制作台的选角里给角色指派这个声音，先生成一章试听。

app 只记录路径，不复制文件，所以**目录加进去以后不要移动或改名**，否则会提示找不到文件。声音包的数据结构见 `packages/fushi_engine/lib/tts/local/irodori_voice_pack.dart`，合成由 `irodori_batch_worker.dart` 执行。

## 检查清单

- [ ] 来源可用，条款已存
- [ ] 先听过「底模 + 参考音频」，确认值得训练
- [ ] 认人、文本、音质三道筛选都过，留出集全听、训练集抽听
- [ ] 留出集与训练集不重叠，`manifest.jsonl` 行数对得上
- [ ] 训练时 GPU 利用率正常，没有显存溢出
- [ ] 多个检查点同句同种子对比，机器初筛通过
- [ ] 选中的版本逐条听过
- [ ] 交付目录齐全，在 app 里用它生成过一章
