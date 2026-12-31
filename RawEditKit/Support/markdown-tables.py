#!/usr/bin/env python3
"""markdown-tables.py > Sources/RawEditHighlight/MarkdownTables.swift

The named characters of HTML, the punctuation and the letter case that Markdown needs, from the copy of
cmark-gfm in RawEditMarkdownEngine: so that both parsers have the same ones.
"""
import os
import re

here = os.path.dirname(os.path.abspath(__file__))
source = f"{here}/../../RawEditMarkdownEngine/Sources/CMarkGFM/src"


def read(name):
	with open(f"{source}/{name}", encoding="utf-8") as file:
		return file.read()


entities = [
	(name, bytes(int(byte) for byte in value.split(",")[:-1]).decode())
	for name, value in re.findall(r'\{\(unsigned char\*\)"([^"]+)", \{([^}]*)\}\}', read("entities.inc"))]
assert len(entities) > 2000 and entities == sorted(entities, key=lambda one: one[0])

folds = {
	int(letter, 16): [int(one, 16) for one in re.findall(r"0x([0-9A-F]+)", to)]
	for letter, to in re.findall(r"case 0x([0-9A-F]+):\s*((?:bufpush\(0x[0-9A-F]+\);\s*)+)break;", read("case_fold_switch.inc"))}
assert len(folds) > 1400
runs = []  # first, last, step, difference
for letter in sorted(folds):
	if len(folds[letter]) > 1:
		continue
	difference = folds[letter][0] - letter
	if runs and runs[-1][3] == difference:
		first, last, step, _ = runs[-1]
		if letter - last == step or first == last and letter - last == 2:
			runs[-1] = (first, letter, letter - last, difference)
			continue
	runs.append((letter, letter, 1, difference))
several = [(letter, to + [0] * (3 - len(to))) for letter, to in sorted(folds.items()) if len(to) > 1]

utf8 = read("utf8.c")
body = utf8[utf8.index("int cmark_utf8proc_is_punctuation"):]
signs = []
for first, last, single in re.findall(r"uc >= (\d+) && uc <= (\d+)|uc == (\d+)", body):
	signs.append((int(first or single), int(last or single)))
assert signs == sorted(signs) and len(signs) > 100


def rows(items, width=112):
	line = "\t\t"
	for item in items:
		if len(line) + len(item) > width:
			yield line.rstrip()
			line = "\t\t"
		line += item + " "
	yield line.rstrip()


def literal(text):
	return "".join(c if " " < c < "\x7f" and c not in '"\\' else f"\\u{{{ord(c):X}}}" for c in text)


print("""/// RawEdit: made by Support/markdown-tables.py from the tables of cmark-gfm; not to be edited by hand.

enum MarkdownTables {
	/// Name, U+0001, what it stands for, U+0002; in the order of the names' bytes.
	static let entities: StaticString = \"\"\"""")
line = ""
for name, value in entities:
	record = f"{name}\\u{{1}}{literal(value)}\\u{{2}}"
	if len(line) + len(record) > 112:
		print(f"\t\t{line}\\")
		line = ""
	line += record
print(f"\t\t{line}\n\t\t\"\"\"\n")
print("\t/// Punctuation beyond ASCII: from, to.\n\tstatic let punctuation: [(UInt32, UInt32)] = [")
print("\n".join(rows(f"(0x{a:X}, 0x{b:X})," for a, b in signs)))
print("\t]\n\n\t/// Letters that differ only in case: from, to, every how many, what to add.")
print("\tstatic let folds: [(UInt32, UInt32, UInt32, Int32)] = [")
print("\n".join(rows(f"(0x{a:X}, 0x{b:X}, {c}, {d})," for a, b, c, d in runs)))
print("\t]\n\n\t/// Letters that become several; 0 stands for none.\n\tstatic let longFolds: [(UInt32, UInt32, UInt32, UInt32)] = [")
print("\n".join(rows(f"(0x{a:X}, {', '.join(f'0x{one:X}' if one else '0' for one in to)})," for a, to in several)))
print("\t]\n}")
