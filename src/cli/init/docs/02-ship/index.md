# 交付物放哪

稿酬承诺的四样东西，各有一个地址。

| 交付 | 地址 | 怎么构建 |
|---|---|---|
| 产品页 | `/product/` | `zdoc portal`（或单独 `zdoc site`） |
| 博客 | `/blog/` | 同上 |
| 文档 | `/docs/` | `zdoc portal`（或 `zdoc docs docs --output public/docs --url-prefix /docs`） |
| 词条 | `/wiki/` | `zdoc portal`（或 `zdoc wiki wiki --output public/wiki --url-prefix /wiki`） |
| 论文 | `/book/` | `zdoc portal`（或 `zdoc ebook book --output public/book --url-prefix /book`） |

推荐一条命令：`zdoc portal`。它会把落地页、博客、文档、词条和论文写进同一个 `public/`，落地页上的 `/blog/`、`/docs/`、`/wiki/` 和 `/book/` 就能打开。
