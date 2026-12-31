#!/usr/bin/env python3
"""Makes Sources/RawEditEditor/CharacterWidths.swift from the Unicode Character Database.

    character-widths.py FOLDER > Sources/RawEditEditor/CharacterWidths.swift

FOLDER holds these files of https://www.unicode.org/Public/UCD/latest/ucd/:
EastAsianWidth.txt, extracted/DerivedGeneralCategory.txt, emoji/emoji-variation-sequences.txt
(all three directly in it).
"""
import re
import sys

LIMIT = 0x40000  # what is above is told apart in the code
folder = sys.argv[1]


def lines(name):
	with open(f"{folder}/{name}", encoding="utf-8") as file:
		return file.read().splitlines()


def ranges(name, defaults=False):
	"""(first, last, value) of each line; first the defaults of what has no line of its own."""
	pattern = r"([0-9A-F]+)(?:\.\.([0-9A-F]+))?\s*;\s*(\w+)"
	found = lines(name)
	if defaults:
		for line in found:
			match = re.match(r"# @missing: " + pattern, line)
			if match:
				yield int(match[1], 16), int(match[2] or match[1], 16), match[3]
	for line in found:
		match = re.match(pattern, line)
		if match:
			yield int(match[1], 16), int(match[2] or match[1], 16), match[3]


version = re.match(r"# EastAsianWidth-([\d.]+)\.txt", lines("EastAsianWidth.txt")[0])[1]
assert version in lines("DerivedGeneralCategory.txt")[0]

codes = [1] * 0x110000
for first, last, value in ranges("EastAsianWidth.txt", defaults=True):
	if first >= 0x300 or last >= 0x300:
		for v in range(max(first, 0x300), last + 1):
			codes[v] = 2 if value in ("W", "F", "Wide", "Fullwidth") else 1
for first, last, value in ranges("DerivedGeneralCategory.txt"):
	if value in ("Mn", "Me", "Cf"):
		for v in range(max(first, 0x300), last + 1):
			codes[v] = 0
for line in lines("emoji-variation-sequences.txt"):
	match = re.match(r"([0-9A-F]+) FE0F\s*;", line)
	if match and int(match[1], 16) > 0x7F and codes[int(match[1], 16)] == 1:
		codes[int(match[1], 16)] = 3

above = {}
for v in range(LIMIT, 0x110000):
	if codes[v] != 1:
		above.setdefault(codes[v], []).append(v)
assert set(above) == {0} and above[0] == [0xE0001, *range(0xE0020, 0xE0080), *range(0xE0100, 0xE01F0)], above

blocks, index = [], []
for start in range(0, LIMIT, 256):
	block = tuple(codes[start:start + 256])
	if block not in blocks:
		blocks.append(block)
	index.append(blocks.index(block))
words = [sum(code << (2 * i) for i, code in enumerate(block[at:at + 32])) for block in blocks for at in range(0, 256, 32)]


def table(values, per_line):
	return "\n".join("\t\t" + " ".join(f"{v}," for v in values[i:i + per_line]) for i in range(0, len(values), per_line))


print(f"""// Made by Support/character-widths.py from the Unicode Character Database {version}; not to be edited.
// Data: © Unicode, Inc., https://www.unicode.org/terms_of_use.html

/// How many cells of the grid each character takes, the same for every program that shows text
/// with this package: below U+0300 one; nothing for marks and invisible signs (general category
/// Mn, Me, Cf); two for East Asian wide and full-width ones, which most emoji are; one for all
/// others.
enum CharacterWidths {{
	static let unicodeVersion = "{version}"

	/// 0, 1 or 2 cells, or 3: one cell, but two if U+FE0F comes right after it (it then has the
	/// colours of an emoji).
	@inline(__always)
	static func code(_ value: UInt32) -> Int {{
		guard value < 0x{LIMIT:X} else {{
			return value == 0xE0001 || (0xE0020...0xE007F).contains(value) || (0xE0100...0xE01EF).contains(value) ? 0 : 1
		}}
		let word = Int(index[Int(value >> 8)]) << 3 | Int(value >> 5 & 7)
		return Int(truncatingIfNeeded: words[word] >> UInt64((value & 31) << 1) & 3)
	}}

	/// Which block of `words` describes each 256 characters.
	private static let index: [UInt8] = [
{table(index, 32)}
	]

	/// Two bits for each character, eight words for a block.
	private static let words: [UInt64] = [
{table([f"0x{w:X}" for w in words], 6)}
	]
}}""")
print(len(blocks), "blocks", file=sys.stderr)
import json
if len(sys.argv) > 2:
	json.dump(codes[:LIMIT], open(sys.argv[2], "w"))
