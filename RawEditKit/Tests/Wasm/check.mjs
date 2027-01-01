// check.mjs MODULE FILE NAME WRAPS SEED STEPS EVERY: the same as main.swift, on the module.
import { readFileSync } from 'node:fs'

const [path, file, name, ...rest] = process.argv.slice(2)
const [wraps, seed, steps, every] = rest.map(Number)
const module = await WebAssembly.compile(readFileSync(path))
const env = {}
for (const { name } of WebAssembly.Module.imports(module)) {
	// A function that is missing at link time.
	env[name] = () => { throw new Error(`missing: ${name}`) }
}
const x = (await WebAssembly.instantiate(module, { env })).exports
const put = bytes => {
	const at = x.t_buffer(bytes.length)
	new Uint8Array(x.memory.buffer).set(bytes, at)
	return at
}
const text = readFileSync(file), label = new TextEncoder().encode(name)
const at = put(text), labelAt = put(label)
x.t_open(at, text.length, labelAt, label.length, wraps, seed)
x.t_free(labelAt)
const start = performance.now()
for (let step = every; step <= steps; step += every) {
	x.t_steps(every)
	console.log(step, BigInt.asUintN(64, x.t_mark()).toString(16))
}
if (name.endsWith('.md')) console.log('page', BigInt.asUintN(64, x.t_page(at, text.length)).toString(16))
x.t_free(at)
const counts = [0, 1, 2, 3, 4, 5, 6].map(i => x.t_count(i)).join(', ')
console.error(`wasm ${name} ${wraps}: ${x.t_pieces()} pieces, ${x.t_size()} bytes, counts [${counts}], ` +
	`${Math.round(performance.now() - start)} ms, ${x.memory.buffer.byteLength >> 20} MB`)
