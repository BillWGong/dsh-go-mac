import { useState } from 'react';
import { BREW, LINKS } from '../lib/data';
import { Magnetic } from './Magnetic';
import { RevealTitle } from './Reveal';

export function Install() {
  const [copied, setCopied] = useState(false);
  const copy = async () => {
    try {
      await navigator.clipboard.writeText(BREW);
      setCopied(true);
      setTimeout(() => setCopied(false), 1800);
    } catch { /* no clipboard */ }
  };

  return (
    <section className="section install" id="install">
      <div className="shell">
        <span className="kicker">05 / INSTALL</span>
        <RevealTitle>装上，<em>再评判</em>。</RevealTitle>
        <p className="install-note">
          v2.4.0 强烈建议所有用户更新：安装包缩减约 46%（350.9 MB → 约 191 MB），优化启动、引擎初始化与退出流程，降低空闲资源占用；内置运行时升级到 macos-r9（DSH 0.3.0-rc.2 + Node 24 + bridge 0.5.0）。新增蜂巢桌面版、Mission Control、交付中心、Agent Hub、公告中心与 2027 元旦彩蛋，所有页面统一适配 macOS 原生窗口安全区；DSH Insights 默认关闭，可在「设置 › 隐私与分享」开启、关闭或删除。升级会保留对话、插件和设置。当前构建为 ad-hoc 签名（未公证），继续使用 SHA-256 校验的完整 DMG 更新；本版本暂未开发 skydive 服务，请等待下一版本。
        </p>

        <div className="install-grid">
          <div className="terminal">
            <div className="term-head"><i /><i /><i /><span>zsh — dsh-go</span></div>
            <button className="copy" onClick={copy}>{copied ? '已复制' : '复制命令'}</button>
            <pre><code><span className="prompt">$</span> brew install --cask <span className="hl">BillWGong/tap/dsh-go-mac</span>{'\n\n'}<span className="dimc"># 或下载 DMG（Apple Silicon / macOS 12+）</span>{'\n'}<span className="prompt">$</span> open {LINKS.download}{'\n\n'}<span className="dimc"># 未签名构建被 Gatekeeper 拦住时</span>{'\n'}<span className="prompt">$</span> xattr -dr com.apple.quarantine "/Applications/DSH Go Mac.app"</code></pre>
            <div className="term-foot"><span>首次启动 · 选「连接官方 DSH」或「本机」</span><a href={LINKS.download} target="_blank" rel="noopener">下载 DMG（v2.4.0）↗</a> <a href={LINKS.release} target="_blank" rel="noopener">Release 与校验值 ↗</a></div>
          </div>

          <div>
            <ol className="steps">
              <li><b>01</b><span>已在用官方 DSH：启动后选「连接官方 DSH」，不装运行时，读同一个 <code>~/.dsh</code>。</span></li>
              <li><b>02</b><span>想让 Mac 自己跑：选「本机」，安装约 713 MB 运行时。</span></li>
              <li><b>03</b><span>连远程：选「远程主机」，SSH 或 DSH Remote。</span></li>
            </ol>
            <a className="star-card" href={LINKS.original} target="_blank" rel="noopener">
              <span className="star-k"><span>最重要的事</span><span>STAR THE ORIGINAL ↗</span></span>
              <b>先给原作者点一个 star。</b>
              <p>DSH Go Mac 基于 ccch1mneyyy 的 DSH Go 技术生态，独立为 macOS 设计。没有原作者的 DSH Go，就没有 DSH Go Mac。</p>
              <span className="arrow">github.com/ccch1mneyyy/dsh-go →</span>
            </a>
          </div>
        </div>
      </div>
    </section>
  );
}
