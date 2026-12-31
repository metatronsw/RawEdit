// Runs the engine as WebAssembly on the samples of the tests, and on a folder of more of them
// (`in/name`, `vart/name.n`, `vart/name.p`) if one is given.
import { readFileSync, readdirSync } from "node:fs";

const [, , file, fixtures, folder] = process.argv;
const module = new WebAssembly.Module(readFileSync(file));
const imports = WebAssembly.Module.imports(module).map(one => one.name);
if (imports.length) throw new Error("imports: " + imports.join(" "));
const wasm = new WebAssembly.Instance(module).exports;

function render(text, places, own = false) {
	const address = wasm.md_buffer(text.length);
	new Uint8Array(wasm.memory.buffer, address, text.length).set(text);
	const count = (own ? wasm.md_write : wasm.md_render)(address, text.length, places ? 1 : 0);
	return Buffer.from(new Uint8Array(wasm.memory.buffer, wasm.md_result(), count));
}

let checked = 0, slowest = [0, ""];
const different = [], ownDifferent = [];
function check(name, text, wanted, places) {
	const start = performance.now();
	if (!render(text, places).equals(wanted)) different.push(name);
	const time = performance.now() - start;
	if (time > slowest[0]) slowest = [time, `${name}, ${text.length} bytes`];
	if (!render(text, places, true).equals(render(text, places))) ownDifferent.push(name);
	checked += 1;
}
for (const sample of JSON.parse(readFileSync(fixtures, "utf8"))) {
	check(sample.name, Buffer.from(sample.text), Buffer.from(sample.plain), false);
	check(sample.name, Buffer.from(sample.text), Buffer.from(sample.placed), true);
}
if (folder) for (const name of readdirSync(folder + "/in").sort()) {
	const text = readFileSync(`${folder}/in/${name}`);
	check(name + ".n", text, readFileSync(`${folder}/vart/${name}.n`), false);
	check(name + ".p", text, readFileSync(`${folder}/vart/${name}.p`), true);
}
// Texts that nest deeply or are not text at all: the stack is small here, and a crash throws.
for (const odd of [">", "[", "*a ", "- ", "![", "`a", "|", "<a ", "~~~js\n`${", "```md\n> ", "\xff\xc0", "\0"]) {
	for (const start of ["", "| a |\n|---|\n"]) {
		const text = Buffer.from(start + odd.repeat(50_000), "latin1");
		if (!render(text, true, true).equals(render(text, true))) ownDifferent.push(JSON.stringify(start + odd));
	}
}
render(Buffer.alloc(0), true);
console.log(`checked: ${checked}, different: ${different.length} ${different.join(" ")}`);
console.log(`own parser, different from cmark: ${ownDifferent.length} ${ownDifferent.join(" ")}`);
console.log(`slowest: ${slowest[0].toFixed(1)} ms (${slowest[1]}), memory: ${wasm.memory.buffer.byteLength >> 20} MB`);
const expected = new Set(["own-langs.n", "own-langs.p", "own-pua.n", "own-pua.p"]);
if (ownDifferent.length || different.some(name => !expected.has(name))) process.exit(1);
