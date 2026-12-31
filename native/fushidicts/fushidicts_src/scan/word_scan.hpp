#pragma once

#include <cstddef>
#include <string>
#include <vector>

// 查词游标扫描的候选前缀生成（词边界感知，对齐 Yomitan searchResolution）。
//
// 从 text 开头锚定，取前 min(scan_length, 长度) 个码点为最长窗口，逐步缩短，
// 产出「由长到短」的候选前缀串，供逐个做文本归一化 + 去屈折 + 精确查询。
//
// 关键规则：禁止把切点落在两个「空格分词类字母」之间（拉丁/西里尔/希腊/阿拉伯/
// 希伯来/亚美尼亚/格鲁吉亚），从而不会在单词中间切出无意义的词头片段；
// CJK 汉字/假名/谚文不属于该类 → 它们之间所有切点照旧合法（日语逐码点，零变化）。
// 以空白结尾的前缀属冗余（更短的去空白前缀已覆盖），一并丢弃。
std::vector<std::string> scan_candidates(const std::string& text, std::size_t scan_length);

// 空格分词类字母（拉丁/西里尔/希腊/阿拉伯/希伯来/亚美尼亚/格鲁吉亚/天城文）：上面「切点不得落在两个
// 这类字母之间」的同一判据。
bool is_space_delimited_letter(char32_t c);

// 天城文码点（含吠陀扩展与天城文扩展区的标点 / 数字）与其中的字母 / 元音附标。
bool is_devanagari_cp(char32_t c);
bool is_devanagari_letter(char32_t c);

// [c] 是否词内字符：空格分词类字母、软连字符 U+00AD，以及紧邻天城文字母的零宽连接/
// 非连接符 U+200C/U+200D（合字与半形控制，如 क्‍ष / र्‍य / श्रीमान्‌）。其他文字里的 U+200C/U+200D
// 不算（波斯语半空格 کتاب‌ها 必须能在那里切出词干），所以要看两侧的码点 [before] / [after]
// （没有时传 0）。语料词元化（tokenize.hpp 的 tokenize_corpus）也用它决定未命中时整词跳过，
// 而不是从词中间起查。
bool is_word_internal(char32_t before, char32_t c, char32_t after);
