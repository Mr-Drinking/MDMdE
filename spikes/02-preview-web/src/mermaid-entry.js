/*!
 * SPDX-License-Identifier: GPL-3.0-only
 * Copyright (c) 2026 Mr. Drinking.
 * Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.
 */
// Mermaid 的打包入口。产物是 dist/vendor/mermaid.min.js，和 Mermaid 自带的同名文件一样挂到 window.mermaid。
// 自己打包而不是整文件复制，一是为了去掉 Eclipse ELK（EPL-2.0，见 ADR-009 和 build.mjs 的 noElk），
// 二是让 esbuild 的 metafile 列出真正打进去的每个包，用来生成第三方声明。
import mermaid from 'mermaid';

window.mermaid = mermaid;
