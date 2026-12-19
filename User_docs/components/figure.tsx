'use client';
import { ImageZoom } from 'fumadocs-ui/components/image-zoom';
import { DocsImage } from './docs-image';

type FigureProps = { src: string; alt?: string; caption?: string; markers?: string };

export function Figure({ src, alt = '', caption, markers }: FigureProps) {
  const points = markers ? markers.split(';').map(pair => pair.split(',').map(Number) as [number, number]) : [];
  return <figure className="docs-figure">
    <div className="docs-figure-frame">
      <ImageZoom src={src} alt={alt} caption={caption}>
        <DocsImage src={src} alt={alt} />
      </ImageZoom>
      {points.map(([x, y], index) => <span key={index} className="docs-figure-marker" style={{ left: `${x}%`, top: `${y}%` }} aria-hidden="true">{index + 1}</span>)}
    </div>
    {caption && <figcaption>{caption}</figcaption>}
  </figure>;
}
