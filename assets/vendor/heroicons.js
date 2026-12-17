const plugin = require("tailwindcss/plugin")
const fs = require("fs")
const path = require("path")

module.exports = plugin(function({matchComponents, theme}) {
  let iconsDir = path.join(__dirname, "../../deps/heroicons/optimized")
  let values = {}
  let icons = [
    ["", "/24/outline"],
    ["-solid", "/24/solid"],
    ["-mini", "/20/solid"],
    ["-micro", "/16/solid"]
  ]
  icons.forEach(([suffix, dir]) => {
    fs.readdirSync(path.join(iconsDir, dir)).forEach(file => {
      let name = path.basename(file, ".svg") + suffix
      values[name] = {name, fullPath: path.join(iconsDir, dir, file)}
    })
  })
  matchComponents({
    "hero": ({name, fullPath}) => {
      // Minify the SVG and only percent-encode characters that are unsafe in
      // a quoted data URI. encodeURIComponent() inflated the CSS ~2x because it
      // escaped slashes, colons, quotes, commas, etc.
      let content = fs
        .readFileSync(fullPath, "utf8")
        .replace(/\r?\n|\r/g, "")
        .replace(/\s{2,}/g, " ")
        .replace(/>\s+</g, "><")
        .replace(/\s*\/>/g, "/>")
        .replace(/\s*>/g, ">")
        .replace(/aria-hidden="true"/g, "")
        .replace(/\sdata-slot="icon"/g, "")
        .replace(/"/g, "'")
        .replace(/%(?!20|23|3C|3E)/g, "%25")
        .replace(/#/g, "%23")
        .replace(/</g, "%3C")
        .replace(/>/g, "%3E")
        .replace(/ /g, "%20")
      let size = theme("spacing.6")
      if (name.endsWith("-mini")) {
        size = theme("spacing.5")
      } else if (name.endsWith("-micro")) {
        size = theme("spacing.4")
      }
      return {
        [`--hero-${name}`]: `url("data:image/svg+xml;utf8,${content}")`,
        "-webkit-mask": `var(--hero-${name})`,
        "mask": `var(--hero-${name})`,
        "mask-repeat": "no-repeat",
        "background-color": "currentColor",
        "vertical-align": "middle",
        "display": "inline-block",
        "width": size,
        "height": size
      }
    }
  }, {values})
})
