// Loads the plugin's QML JavaScript libraries (`.pragma library` files with
// `.import` lines) as plain objects for Node tests.
import { readFileSync } from "node:fs"
import { join, dirname } from "node:path"
import { fileURLToPath } from "node:url"

const dataDir = join(dirname(fileURLToPath(import.meta.url)), "../data")

function topLevelNames(src) {
  const names = new Set()
  for (const m of src.matchAll(/^(?:function\s+([A-Za-z_$][\w$]*)|var\s+([A-Za-z_$][\w$]*))/gm))
    names.add(m[1] || m[2])
  return [...names]
}

// imports: { alias: object } for `.import "X.js" as alias` lines.
export function loadLibrary(file, imports = {}) {
  const src = readFileSync(join(dataDir, file), "utf8")
    .replace(/^\.pragma library\s*$/m, "")
    .replace(/^\.import .*$/gm, "")
  const names = topLevelNames(src)
  const aliases = Object.keys(imports)
  return new Function(...aliases, src + "\nreturn {" + names.join(",") + "}")(...aliases.map(a => imports[a]))
}

export const Decimal = loadLibrary("Decimal.js")
export const Db = loadLibrary("Db.js", { D: Decimal })
