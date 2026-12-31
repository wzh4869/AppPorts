import defaultMdxComponents from 'fumadocs-ui/mdx';
import type { MDXComponents } from 'mdx/types';
import { Callout } from 'fumadocs-ui/components/callout';
import { Step as DocsStep, Steps } from 'fumadocs-ui/components/steps';
import type { ReactNode } from 'react';
import { Mermaid } from './mermaid';
import { SponsorList } from './sponsors';
import { DocsImage } from './docs-image';
import { Figure } from './figure';
function Step({ title, children }: { title?: string; children?: ReactNode }) {
  return <DocsStep>{title && <p className="step-title">{title}</p>}{children}</DocsStep>;
}
export function getMDXComponents(components?: MDXComponents) {
  return { ...defaultMdxComponents, img: DocsImage, Callout, Mermaid, SponsorList, Steps, Step, Figure, ...components } satisfies MDXComponents;
}
export const useMDXComponents = getMDXComponents;
declare global { type MDXProvidedComponents = ReturnType<typeof getMDXComponents>; }
