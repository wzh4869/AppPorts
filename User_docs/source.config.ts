import { defineConfig } from 'fumadocs-mdx/config';

export default defineConfig({
  mdxOptions: {
    // DocsImage renders plain <img> and discards build-time width/height;
    // disabling remarkImage avoids remote image fetch timeouts in CI and prevents
    // local public images (such as /thanks.jpg) from turning into static import objects ([object Object]).
    remarkImageOptions: false,
  },
});
