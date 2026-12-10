import { defineConfig, type Plugin } from "vite";

function katexWoff2Only(): Plugin {
  return {
    name: "katex-woff2-only",
    enforce: "pre",
    transform(code, id) {
      if (!id.endsWith("katex/dist/katex.min.css") && !id.endsWith("katex/dist/katex.css")) {
        return null;
      }
      // Keep only woff2 font faces; Safari 17+ / WKWebView supports woff2 natively
      // and AgentWebSchemeHandler serves .woff2 exclusively.
      return code.replace(
        /,url\(fonts\/[^)]+\.(?:woff|ttf)\)\s*format\("(?:woff|truetype)"\)/g,
        "",
      );
    },
  };
}

export default defineConfig({
  base: "./",
  plugins: [katexWoff2Only()],
  build: {
    target: "safari17",
    outDir: "../Macterm/Resources/agent-web",
    emptyOutDir: true,
    modulePreload: false,
    assetsInlineLimit: 0,
  },
});
