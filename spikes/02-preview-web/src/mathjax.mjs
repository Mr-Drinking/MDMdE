// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Mr. Drinking.
// Additional permissions and terms under GPLv3 section 7: see LINKING-EXCEPTION.md and TRADEMARKS.md.

// v3 的 tex-svg-full 内置了这些扩展，v4 的 tex-svg 不会自动加载它们。
const preload = ['cases', 'centernot', 'colortbl', 'empheq', 'gensymb', 'mathtools', 'textcomp', 'upgreek'];

// 构建脚本与预览页共用这份清单。只允许加载随包分发的扩展，不开放 texhtml 和 setoptions。
export const texExtensions = [
  ...preload, 'action', 'amscd', 'bbox', 'boldsymbol', 'braket', 'bussproofs', 'cancel',
  'color', 'enclose', 'extpfeil', 'html', 'mhchem', 'unicode', 'verb',
];

let loading;

export function loadMathJax(scriptBase) {
  if (loading) return loading;
  // <base> 已指向文稿，主脚本、扩展和字体都要从预览页自身的来源加载。
  const mathjax = new URL('vendor/mathjax', scriptBase).href;
  const fonts = mathjax + '/fonts';
  loading = new Promise((resolve, reject) => {
    window.MathJax = {
      loader: {
        paths: { mathjax, fonts },
        load: ['ui/safe', 'a11y/assistive-mml', ...preload.map((name) => '[tex]/' + name)],
        failed: reject,
      },
      tex: {
        tags: 'ams',
        inlineMath: [],
        displayMath: [],
        packages: { '[+]': preload },
        require: {
          defaultAllow: false,
          allow: Object.fromEntries(texExtensions.map((name) => [name, true])),
        },
      },
      output: { fontPath: fonts + '/mathjax-newcm-font' },
      svg: { fontCache: 'local', mtextInheritFont: true, merrorInheritFont: true },
      options: {
        // 延续 v3 的隐藏 MathML，交给系统朗读。v4 的语音引擎需要额外的 Web Worker。
        enableMenu: false,
        enableExplorer: false,
        enableEnrichment: false,
        enableSpeech: false,
        enableBraille: false,
        enableAssistiveMml: true,
        menuOptions: { settings: { speech: false, braille: false, assistiveMml: true } },
        renderActions: { addMenu: [] },
        safeOptions: {
          allow: { URLs: 'safe', classes: 'safe', cssIDs: 'safe', styles: 'none' },
        },
      },
      startup: { typeset: false },
    };
    const script = document.createElement('script');
    script.src = mathjax + '/tex-svg.js';
    script.onerror = () => reject(new Error('MathJax 加载失败'));
    script.onload = () => {
      // 等安全扩展和排版器全部就绪，主脚本的 load 事件只表示入口执行完毕。
      const mj = window.MathJax;
      mj.startup.promise.then(() => {
        // 仅检查 <head>，避免正文恶意 <div id="MJX-SVG-styles"> 造成 DOM Clobbering 阻断样式注入
        if (!document.head.querySelector('#MJX-SVG-styles')) document.head.appendChild(mj.svgStylesheet());
        resolve(mj);
      }).catch(reject);
    };
    document.head.appendChild(script);
  }).catch((error) => {
    loading = undefined;
    throw error;
  });
  return loading;
}
