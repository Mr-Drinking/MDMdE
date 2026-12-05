// JIT 判断用的小基准。同一份脚本在预览页、关闭 JIT 的网页、模拟的 https / http 页面和 App 内的 JSContext 里各跑一遍。
// 只有解释器（没有 JIT）时，这类紧凑的循环、Math 调用和正则要慢一个数量级；与「已知关闭 JIT」的环境比一比，
// 就知道某个环境里 JIT 是否开着。JavaScript 本身没有查询 JIT 状态的接口，只能这样间接判断。
// 普通脚本（不是模块）：网页里经 evaluateJavaScript 注入，JSContext 里经 evaluateScript 载入。
(function () {
  'use strict';
  // 网页里用 performance.now()；JSContext 没有 performance，由宿主注入 __nativeNow（毫秒）。
  var now = (typeof performance !== 'undefined' && typeof performance.now === 'function')
    ? function () { return performance.now(); }
    : (typeof __nativeNow === 'function' ? __nativeNow : function () { return Date.now(); });

  function integers(n) {
    var s = 0;
    for (var i = 0; i < n; i++) s = (s + ((i * 31) ^ (i >>> 3))) | 0;
    return s;
  }

  function floats(n) {
    var x = 0.5;
    var y = 0;
    for (var i = 0; i < n; i++) {
      x = x * 1.0000001 + 0.000001;
      y += Math.sqrt(x);
    }
    return y;
  }

  function objects(n) {
    var points = [];
    for (var i = 0; i < 1000; i++) points.push({ x: i, y: i * 2, z: i * 3 });
    var s = 0;
    for (var r = 0; r < n / 1000; r++) {
      for (var j = 0; j < points.length; j++) {
        var p = points[j];
        s += p.x + p.y - p.z;
      }
    }
    return s;
  }

  // 正则有自己的 JIT（YARR）。markdown-it 大量用正则，这一项与预览的关系最直接。
  var text = '';
  for (var t = 0; t < 200; t++) text += '## 标题 ' + t + ' 见[第 ' + t + ' 篇](./note-' + t + '.md)，**加粗**与 `代码`\n';
  function regexps(n) {
    var re = /\[([^\]]+)\]\(([^)]+)\)|\*\*([^*]+)\*\*|`([^`]+)`/g;
    var c = 0;
    for (var r = 0; r < n; r++) {
      re.lastIndex = 0;
      while (re.exec(text)) c++;
    }
    return c;
  }

  // 字符串拼接与拆分主要在运行时的 C++ 里，JIT 影响小，作为参照。
  function strings(n) {
    var parts = [];
    for (var i = 0; i < n; i++) parts.push('第' + i + '行：' + (i % 7 ? '正文' : '标题'));
    return parts.join('\n').split('\n').length;
  }

  var KERNELS = [
    ['整数循环', integers, 10000000],
    ['浮点与 Math', floats, 2000000],
    ['对象属性', objects, 5000000],
    ['正则', regexps, 300],
    ['字符串', strings, 200000],
  ];

  globalThis.JITProbe = {
    // 返回 JSON 字符串：{ kernels: [[名称, 毫秒], …], total: 毫秒 }
    run: function (scale) {
      scale = scale || 1;
      var kernels = [];
      var total = 0;
      var sink = 0;
      for (var k = 0; k < KERNELS.length; k++) {
        var t0 = now();
        sink += Number(KERNELS[k][1](Math.max(1, Math.round(KERNELS[k][2] * scale)))) || 0;
        var dt = now() - t0;
        kernels.push([KERNELS[k][0], Math.round(dt * 10) / 10]);
        total += dt;
      }
      return JSON.stringify({ kernels: kernels, total: Math.round(total * 10) / 10, sink: sink });
    },
  };
})();
