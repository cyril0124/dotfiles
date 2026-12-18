---
name: dense-output
description: Use when asked to compress a reply or deliverable into scannable, high-density form without losing key information.
---

# Dense Output

## Bad

低信息密度：
- 长篇大论（不管简单与复杂）
- 大段文字
- 有效信息混杂在无效信息中
- 需要用户完整阅读后提取出有效信息
- 夹杂很多与用户的对话残留内容

例子：
```
xxx<useful info>xxxxxx<slop>, xxxxxxx, <slop>, xxxxx<slop>. xxxx
xxxxxxxxxxxxxxx<useful info>xxxxxxxxxxxxx. xxxxxxxxxx<slop>. xxx
xxxxxxxx. <slop>xxxxxxxxxxxxxxxxxx<useful info>xx.
```

## Good

高信息密度：
- 分点描述
- 没有废话
- 直击要害
- 一眼看到都是关键信息
- 没有用户对话残留内容
- ADHD 友好
- 简洁清爽

例子：
```
- <useful info>
- <useful info>
- <useful info>
```

格式不限制死（重点是内容的高密度，不是 markdown 排版，不一定是严格按照上面的模板）：
```
<useful info>
- <useful info>
- <useful info>
- <useful info>

# <section>

## <subsection>

<useful info>
- <useful info>
- <useful info>
- <useful info>

1. <useful info>
2. <useful info>
3. <useful info>
```

## Compression Report

额外简单跟用户说明压缩效果，用百分比表示，例如：100%（压缩前） -> 60%（压缩后）。百分比按字符数计算，不按行数。

## Constraints

- 在保留原意、功能、必要信息和可读性的前提下，尽量提高信息密度，重点消除冗余、合并重复信息、简化表达结构。
- 交付前逐项核对：原文中的每个数字、条件、限定词、因果关系和结论，都能在结果中找到对应；找不到的补回。
- 不要为减少字数而抠字眼：保留 `AAA的BB` 中必要的限定 `AAA的`；不要仅因某个词更短就用它替换原词。
- 按内容灵活处理：适合压缩的部分尽量压缩，其余保留原文；无法进一步压缩时，说明原因。
- 设原文字符数为 A、压缩后为 B，须满足 B ≤ A。若 B > A，应重新修改；B = A 仅表示字数未增加，不能据此认定信息密度提高。
- 不止适用于文字内容，代码的注释也是目标（前提是用户有要求）
- 本 SKILL 最终要达到的效果是：保留关键内容、减少 token 消耗、用户阅读顺畅
