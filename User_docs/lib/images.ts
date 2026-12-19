import images from '@/config/images.json';

export type ImageRecord = { url: string; width: number; height: number; bytes: number; locale: string; scene: string; variant?: string };
const records = Object.values(images as Record<string, ImageRecord>);

export function findImage(scene: string, locale: string, variant?: string): ImageRecord | undefined {
  return records.find(image => image.scene === scene && image.locale === locale && (variant === undefined || (image.variant ?? 'light') === variant));
}
