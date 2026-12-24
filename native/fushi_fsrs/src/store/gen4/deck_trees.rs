//! 常驻牌组树：一个打开的库文件（Primary）每个集合一份，读写命令共用（`cmd/mod.rs` [super::cmd] 的 `deck_tree`）。
//!
//! 拼一棵树要逐个牌组读修改行、解操作体、拼视图：200 个牌组的库上一次约 13 ms，「作答并取下一张」一次拼三遍（预览、
//! 盖生效配置、排队）。树只随牌组类的写入变，所以拼一次留着，由写连接上的临时触发器（`cmd/study.rs` `install_touch`，
//! 与出卡会话的待重读同一组）作废。
//!
//! # 作废判据：拼树读的每一张表
//!
//! | 表 | 为什么 | 怎么记 |
//! |---|---|---|
//! | `ent_ix` 里种类 = 牌组的行 | 有哪些牌组、各自的定义 | 每行增删改 |
//! | `reg_ix` 里种类 = 牌组的行 | 名字、父牌组、上限、排程设置…… | 每行增删改（操作体按操作主键取，写下后不变） |
//! | `alias_ix` 里 `canon != id` 的行 | 牌组 / 父牌组归到哪个规范 ID | 按净变化（撤销会让整表删了再原样写回） |
//! | `alias_writer_ix` | 归回的写入者改变谁支配谁（范围记录 `derive_cfg` 与它同一次重建写下） | 每行增删改（没有归回写入者的库恒为空） |
//! | `collections.salts` | 值里嵌的带盐内置 ID 归到哪里 | 这一列的改动、行的增删 |
//!
//! 默认牌组取自缓存配置（`derive_cfg`），不经触发器：取用时按请求方此刻读到的默认牌组比（[DeckTrees::get]）。
//!
//! # 读快照与常驻树是不是同一版
//!
//! 代数 [St::gen] 在写连接回到自动提交、期间动过上面几张表时 +1（[DeckTrees::settle]）；动过而事务还没结束时记
//! [St::pending]。一条命令在开事务**之前**取一次记号（[DeckTrees::mark]，`cmd::snapshot` / `Truth::tx_immediate`），
//! 读快照钉住**之后**再取一次：两次相同（都不在 pending、代数相同）就说明这期间没有牌组类的提交，快照里的牌组正是
//! 这一代的，常驻树可以用、现拼的也可以留下。对不上（夹着别人的提交，或这条命令自己的事务里改过牌组）就现拼一份自用、
//! 不留。只取开头或只取后头都不够：前者漏掉「取完记号、钉住快照之前」的提交，后者把旧快照当成新的一代。
//!
//! Secondary（只读辅助进程）没有写连接、看不见主进程的写入：[super::kernel] 不给它这份缓存，照旧每次现拼。

use std::collections::HashMap;
use std::sync::{Arc, Mutex, MutexGuard};

use crate::store::sync2::config::DeckTree;

#[derive(Default)]
struct St {
    gen: u64,
    /// 写连接上还没结束的事务动过拼树要读的表。
    pending: bool,
    /// 别名行的净变化（同 `store/queue.rs` `touch_study_net`）：行 → 插入次数减删除次数。
    net: HashMap<String, i64>,
    /// 集合号 → (哪一代的, 树)。
    trees: HashMap<i64, (u64, Arc<DeckTree>)>,
}

impl St {
    fn moving(&self) -> bool {
        self.pending || self.net.values().any(|n| *n != 0)
    }
}

/// 见文件头。
#[derive(Default)]
pub struct DeckTrees {
    st: Mutex<St>,
    /// 测试：现拼过几次。
    #[cfg(test)]
    pub(crate) builds: std::sync::atomic::AtomicUsize,
}

impl DeckTrees {
    fn lock(&self) -> MutexGuard<'_, St> {
        // 锁里只有计数与整份换上的 Arc，毒化了也完好。
        self.st.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// 写连接动了拼树要读的表（触发器调）。
    pub(crate) fn touch(&self) {
        self.lock().pending = true;
    }

    /// 别名行进（[delta] = 1）/ 出（-1）。
    pub(crate) fn touch_net(&self, row: String, delta: i64) {
        *self.lock().net.entry(row).or_default() += delta;
    }

    /// 写连接回到自动提交：动过就换代。被回滚的事务也换（多拼一次，不会漏）。
    pub(crate) fn settle(&self) {
        let mut st = self.lock();
        if st.moving() {
            st.gen += 1;
            st.trees.clear();
        }
        st.pending = false;
        st.net.clear();
    }

    /// 此刻的记号：没有事务正在改牌组时是代数，否则 None。
    pub(crate) fn mark(&self) -> Option<u64> {
        let st = self.lock();
        (!st.moving()).then_some(st.gen)
    }

    /// [col] 在第 [gen] 代的树，默认牌组是 [default] 的才算。
    pub(crate) fn get(&self, col: i64, gen: u64, default: &str) -> Option<Arc<DeckTree>> {
        self.lock()
            .trees
            .get(&col)
            .filter(|(g, tree)| *g == gen && tree.default_deck == default)
            .map(|(_, tree)| Arc::clone(tree))
    }

    /// 留下第 [gen] 代的 [tree]（代数已经往前走了就不留）。
    pub(crate) fn put(&self, col: i64, gen: u64, tree: &Arc<DeckTree>) {
        let mut st = self.lock();
        if st.gen == gen {
            st.trees.insert(col, (gen, Arc::clone(tree)));
        }
    }
}
