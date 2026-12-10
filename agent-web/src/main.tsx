import { render } from "preact";
import "katex/dist/katex.min.css";
import { installBridge } from "./bridge/hostBridge";
import { TranscriptApp } from "./components/TranscriptApp";
import "./theme/styles.css";

const root = document.getElementById("app");
if (root) {
  render(<TranscriptApp />, root);
  installBridge();
}
