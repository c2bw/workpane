import MarkdownIt from "markdown-it";

const markdown = new MarkdownIt({ html: false });

markdown.renderer.rules.link_open = (tokens, index, options, _env, renderer) => {
  const token = tokens[index];
  const href = token.attrGet("href");
  if (/^(https?:\/\/|mailto:)/i.test(href)) {
    token.attrSet("target", "_blank");
    token.attrSet("rel", "noopener noreferrer");
  } else {
    token.attrs = token.attrs.filter(([name]) => name !== "href");
  }
  return renderer.renderToken(tokens, index, options);
};

markdown.renderer.rules.image = (tokens, index, options, env, renderer) => {
  const alt = renderer.renderInlineAsText(tokens[index].children, options, env);
  return markdown.utils.escapeHtml(alt);
};

for (const rule of ["th_open", "td_open"]) {
  markdown.renderer.rules[rule] = (tokens, index, options, _env, renderer) => {
    const token = tokens[index];
    const style = token.attrGet("style");
    const match = style && /text-align\s*:\s*(left|center|right)/i.exec(style);
    if (match) {
      token.attrs = [["class", `align-${match[1].toLowerCase()}`]];
    } else if (style) {
      token.attrs = token.attrs.filter(([name]) => name !== "style");
    }
    return renderer.renderToken(tokens, index, options);
  };
}

export function renderMarkdown(text) {
  return markdown.render(text);
}
