'use client';
import images from '@/config/images.json';
import type { ImageRecord } from '@/lib/images';
import { useText } from './provider';
import { useState, type ComponentProps } from 'react';

const registry = images as Record<string, ImageRecord>;
export function imageName(src?: string) {
  if (!src || /^(?:data|blob):/.test(src)) return undefined;
  const name = src.split('/').pop() ?? '';
  return Object.hasOwn(registry, name) ? name : undefined;
}

export function DocsImage({ src, alt, width: _width, height: _height, ...props }: ComponentProps<'img'>) {
  const t = useText();
  const [failed, setFailed] = useState(false);
  const name = imageName(typeof src === 'string' ? src : undefined);
  const size = name ? { width: registry[name].width, height: registry[name].height } : {};
  if (failed) return <span className="image-unavailable" role="status">{alt || t('演示图片')}: {t('暂时无法加载')}</span>;
  return <img {...props} {...size} src={src} alt={alt || t('操作演示')} className="docs-image" loading="lazy" decoding="async" onError={() => setFailed(true)} />;
}
