import { cpSync, mkdirSync, readFileSync, writeFileSync } from "node:fs"
import { join } from "node:path"
import { articles, type Article } from "./articles"

const base = "https://aayush9029.github.io/RamDisk/"
const repo = "https://github.com/Aayush9029/RamDisk"
const out = join(import.meta.dir, "../docs")
const read = (name: string) => readFileSync(join(import.meta.dir, name), "utf8").trim()
const version = read("../project.yml").match(/MARKETING_VERSION:\s*"([0-9.]+)"/)?.[1]
if (!version) throw Error("Missing app version in project.yml")
const download = `${repo}/releases/download/v${version}/RamDisk-${version}.dmg`
const write = (name: string, bytes: string) => writeFileSync(join(out, name), bytes + "\n")
const esc = (value: string) => value.replaceAll("&", "&amp;").replaceAll('"', "&quot;").replaceAll("<", "&lt;").replaceAll(">", "&gt;")
const arrow = '<svg viewBox="0 0 16 16" width="13" height="13" aria-hidden="true"><path d="M3 13 13 3M4 3h9v9"/></svg>'
const button = `<a class="download" href="${download}">${read("apple.svg")}Download for Mac</a>`
const brand = '<a class="brand" href="@root@"><img src="@root@assets/ramdisk.png" width="48" height="48" alt="">RamDisk</a>'
const pages = new Set<string>()

mkdirSync(out, { recursive: true })
cpSync(join(import.meta.dir, "assets"), join(out, "assets"), { recursive: true })
for (const file of ["styles.css", "site.js"]) write("assets/" + file, read(file))
write(".nojekyll", "")

function page(path: string, title: string, description: string, content: string, article?: Article) {
  if (pages.has(path)) throw Error(`Duplicate page ${path}`)
  pages.add(path)
  const root = path ? "../".repeat(path.split("/").length - 1) : "./"
  const url = base + path
  const schema = article ? {
    "@type": "TechArticle", headline: article.title, description, url, datePublished: "2026-12-13",
    author: { "@type": "Person", name: "Aayush Pokharel", url: "https://github.com/Aayush9029" },
    image: base + "assets/share.jpg"
  } : path ? {
    "@type": "CollectionPage", name: title, url, description
  } : {
    "@type": "SoftwareApplication", name: "RamDisk", url, description, operatingSystem: "macOS 26.0 or later",
    applicationCategory: "UtilitiesApplication", softwareVersion: version, downloadUrl: download,
    screenshot: base + "assets/panel.webp", offers: { "@type": "Offer", price: "0", priceCurrency: "USD" }
  }
  const html = `<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>${esc(title)}</title>
  <meta name="description" content="${esc(description)}">
  <meta name="theme-color" content="#ffffff">
  <link rel="canonical" href="${url}">
  <link rel="icon" href="@root@assets/ramdisk.png">
  <link rel="apple-touch-icon" href="@root@assets/ramdisk.png">
  <link rel="alternate" type="application/rss+xml" title="RamDisk guides" href="@root@feed.xml">
  <meta property="og:title" content="${esc(title)}">
  <meta property="og:description" content="${esc(description)}">
  <meta property="og:type" content="${article ? "article" : "website"}">
  <meta property="og:site_name" content="RamDisk">
  <meta property="og:url" content="${url}">
  <meta property="og:image" content="${base}assets/share.jpg">
  <meta property="og:image:width" content="1200">
  <meta property="og:image:height" content="630">
  <meta property="og:image:alt" content="RamDisk for Mac showing sample disk use by coding agent">
  <meta name="twitter:card" content="summary_large_image">
  <link rel="stylesheet" href="@root@assets/styles.css">
  <script defer src="@root@assets/site.js"></script>
  <script type="application/ld+json">${JSON.stringify({ "@context": "https://schema.org", ...schema })}</script>
</head>
<body>
  <a class="skip" href="#main">Skip to content</a>
  <header>
    ${brand}
    <nav aria-label="Main">
      <a class="wide" href="@root@#features">Features</a>
      <a class="wide" href="@root@#size">Sizing</a>
      <a href="@root@blog/"${path === "blog/" ? ' aria-current="page"' : ""}>Guides</a>
      ${path ? `<a href="${download}">Download${arrow}</a>` : `<a href="${repo}/releases">Releases${arrow}</a>`}
    </nav>
  </header>
  <main id="main">${content}</main>
  <footer>
    ${brand}
    <div><a href="@root@blog/">Guides</a><a href="${repo}">GitHub</a><a href="${repo}/releases">Releases</a><a href="${repo}/issues">Report an issue</a></div>
  </footer>
</body>
</html>`
  mkdirSync(join(out, path), { recursive: true })
  write(path + "index.html", html.replaceAll("@root@", root).replaceAll("@download@", button).replaceAll("@arrow@", arrow))
}

function list(items: Article[]) {
  return `<div class="reading-list">${items.map(item => `
    <a href="@root@blog/${item.slug}/">
      <img src="@root@assets/${item.icon ?? "ramdisk.png"}" alt="" width="48" height="48" loading="lazy">
      <div><h3>${esc(item.title)}</h3><p>${esc(item.summary)}</p></div>
      <span aria-hidden="true">→</span>
    </a>`).join("")}
  </div>`
}

page("", "RamDisk for Mac · Temporary storage for coding agents",
  "Put temporary files and command logs in RAM while your code stays on disk. Free and open source for Codex, Claude Code, Antigravity, T3 Code and OpenCode.",
  read("index.html").replace("@guides@", list(articles.filter(a => a.icon))))

page("blog/", "Guides for coding agents on Mac · RamDisk",
  "How to use a RAM disk with coding agents, measure SSD writes on your Mac, choose a size and save files before ejecting.", `
  <div class="library">
    <div class="section-head">
      <h1>RamDisk guides</h1>
      <p>Connect your agent, check where it writes, and choose how much memory to use.</p>
    </div>
    <h2>Start here</h2>${list(articles.filter(a => a.group === "start"))}
    <h2>Connect your agent</h2>${list(articles.filter(a => a.group === "agent"))}
    <h2>Working with RAM</h2>${list(articles.filter(a => a.group === "usage"))}
    <a class="text-link" href="@root@feed.xml">Subscribe via RSS @arrow@</a>
  </div>`)

for (const article of articles) {
  const related = article.related.map(slug => {
    const link = articles.find(entry => entry.slug === slug)
    if (!link) throw Error("Missing guide " + slug)
    return link
  })
  page(`blog/${article.slug}/`, article.title + " · RamDisk", article.summary, `
    <article>
      <a class="back text-link" href="@root@blog/">← All guides</a>
      <h1>${esc(article.title)}</h1>
      <div class="byline">Aayush Pokharel<span>·</span><time datetime="2026-12-13">December 13, 2026</time></div>
      ${article.body.trim()}
      <div class="get"><img src="@root@assets/ramdisk.png" width="68" height="68" alt=""><div><strong>RamDisk for Mac</strong><small>Free · Apple silicon · macOS 26+</small></div>@download@</div>
      <aside><h2>More guides</h2>${list(related)}</aside>
    </article>`, article)
}

write("sitemap.xml", `<?xml version="1.0" encoding="UTF-8"?>
<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">
${Array.from(pages, path => `  <url><loc>${base}${path}</loc></url>`).join("\n")}
</urlset>`)
write("feed.xml", `<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0"><channel><title>RamDisk guides</title><link>${base}blog/</link>
<description>Temporary storage for coding agents on macOS</description>
${articles.map(article => `<item><title>${esc(article.title)}</title><description>${esc(article.summary)}</description><link>${base}blog/${article.slug}/</link><guid>${base}blog/${article.slug}/</guid></item>`).join("\n")}
</channel></rss>`)
console.log(`Built ${pages.size} pages in ${out}`)
