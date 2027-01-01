import { text, docUrl, type Locale } from '@/lib/i18n';
import { findImage } from '@/lib/images';
import Link from 'next/link';
import { ArrowRight, AppWindow, FolderOpen, HardDrive, LayoutDashboard, LifeBuoy, FlaskConical, type LucideIcon } from 'lucide-react';
type Guide = { icon: LucideIcon; title: string; text: string; slug: string; scene: string };
// Home thumbnails reuse article scenes so each screenshot is shot once per locale.
const guides: Guide[] = [
  { icon: LayoutDashboard, title: '认识界面', text: '五个页面各管什么，按钮都在哪里。', slug: 'interface', scene: 'interface-folders' },
  { icon: AppWindow, title: '迁移应用', text: '了解应用如何移到外置盘，以及迁移后的启动与更新。', slug: 'core', scene: 'interface-apps' },
  { icon: FolderOpen, title: '迁移数据', text: '找到占用空间的数据目录，选择适合的迁移方式。', slug: 'datamigrae/operation', scene: 'interface-app-data' },
  { icon: HardDrive, title: '准备外置存储', text: '了解磁盘格式、连接方式和日常使用的注意事项。', slug: 'storage-guide', scene: 'storage-image-menu' },
  { icon: LifeBuoy, title: '解决使用问题', text: '从遇到的现象出发，找到排查与恢复的方法。', slug: 'faq', scene: 'alert-offline' },
  { icon: FlaskConical, title: '阅读博客', text: '从实验与失败出发，了解迁移方案的选择和边界。', slug: 'blog/overview', scene: 'data-method' },
];
const steps = [
  { title: '安装', text: '把 AppPorts 拖进「应用程序」文件夹。', anchor: 'install', scene: 'install-drag' },
  { title: '授权', text: '打开磁盘访问与自动化权限，让 AppPorts 准备好迁移。', anchor: 'permissions', scene: 'permissions-readiness' },
  { title: '第一次迁移', text: '选一个应用，搬到外置盘，看看它照常启动。', anchor: 'first-move', scene: 'apps-confirm' },
];
export function HomePage({ locale }: { locale: Locale }) {
  const t = (key: string) => text(locale, key);
  const url = (slug: string) => docUrl(locale, slug);
  const heroLight = findImage('interface-overview', locale, 'light');
  const hero = heroLight && { light: heroLight, dark: findImage('interface-overview', locale, 'dark') ?? heroLight };
  return <main className="home-main">
    <section className="home-hero">
      <div className="hero-copy"><p className="eyebrow">APPPORTS / {t('使用文档')}</p><h1>{t('让应用与数据，')}<br />{t('在外置盘上安家。')}</h1>
        <p className="hero-description">{t('把应用和数据搬到外置盘，Mac 空出来，应用照常打开、照常更新。')}</p>
        <div className="hero-actions"><Link className="primary-link" href={url('faststart')}>{t('开始使用')} <ArrowRight size={17} /></Link><Link className="secondary-link" href={url('AppPorts')}>{t('了解 AppPorts')} <ArrowRight size={16} /></Link></div>
      </div>
      <div className="hero-visual">
        {hero ? <div className="hero-shot-wrap">
          {hero.dark !== hero.light && <img className="hero-shot hero-shot-dark" src={hero.dark.url} width={hero.dark.width} height={hero.dark.height} alt={t('AppPorts 总览窗口')} />}
          <img className="hero-shot hero-shot-light" src={hero.light.url} width={hero.light.width} height={hero.light.height} alt={t('AppPorts 总览窗口')} />
        </div> : <div className="storage-visual" aria-hidden="true"><div className="storage-grid" /><div className="source-stack"><span /><span /><div><AppWindow size={31} /><FolderOpen size={30} /></div><p>{t('应用与数据')}</p></div><div className="transfer-line"><i /><i /><i /><ArrowRight size={19} /></div><div className="drive"><div className="drive-face"><img src="/logo.png" alt="" width="46" height="46" /><span className="drive-light" /></div><span className="drive-port" /><p>{t('外置存储')}</p></div></div>}
      </div>
    </section>
    <section className="quick-steps">
      <div className="section-heading"><h2>{t('三步上手')}</h2><Link className="section-more" href={url('faststart')}>{t('跟着做')} <ArrowRight size={16} /></Link></div>
      <ol className="quick-step-grid">{steps.map((step, index) => {
        const shot = findImage(step.scene, locale);
        return <li key={step.anchor}><Link className="quick-step" href={`${url('faststart')}#${step.anchor}`}>
          <div className="quick-step-shot">{shot ? <img src={shot.url} width={shot.width} height={shot.height} alt={t(step.title)} loading="lazy" decoding="async" /> : <span className="quick-step-index">{index + 1}</span>}</div>
          <h3><span className="quick-step-index">{index + 1}</span>{t(step.title)}</h3><p>{t(step.text)}</p>
        </Link></li>;
      })}</ol>
    </section>
    <section className="guides-section"><div className="section-heading"><div><p className="eyebrow">{t('从这里开始')}</p><h2>{t('找到你需要的指南')}</h2></div><p>{t('按你现在想做的事，选择一个入口。')}</p></div><div className="guide-grid">{guides.map(({ icon: Icon, title, text: summary, slug, scene }) => {
      const thumb = findImage(scene, locale);
      return <Link key={slug} href={url(slug)} className="guide-card">
        <div className="guide-thumb">{thumb ? <img src={thumb.url} width={thumb.width} height={thumb.height} alt="" loading="lazy" decoding="async" /> : <Icon className="guide-icon" size={23} />}</div>
        <h3>{t(title)}<ArrowRight size={17} /></h3><p>{t(summary)}</p>
      </Link>;
    })}</div></section>
    <Link href={url('macos-27')} className="upgrade-banner"><span className="upgrade-icon"><LifeBuoy size={23} /></span><div><h2>{t('准备升级 macOS 27？')}</h2><p>{t('先了解旧迁移方式的影响，以及需要完成的检查。')}</p></div><ArrowRight size={20} /></Link>
    <footer className="site-footer"><span>Copyright © 2025–2027 AppPorts Contributors</span><nav aria-label={t('站点信息')}><Link href={url('blog/overview')}>{t('博客')}</Link><Link href={url('sponsor')}>{t('赞助')}</Link><Link href={url('contributing')}>{t('参与贡献')}</Link><Link href={url('archive/overview')}>{t('历史功能归档')}</Link><Link href={url('privacy')}>{t('隐私政策')}</Link><Link href={url('licenses')}>{t('开源许可')}</Link></nav></footer>
  </main>;
}
