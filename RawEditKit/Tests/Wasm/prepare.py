#!/usr/bin/env python3
"""prepare.py SOURCES OUT: copies the sources of RawEditText, RawEditHighlight, RawEditEditor and
RawEditPage (and what stands beside this file) for Embedded Swift, as one module.

Embedded Swift can only throw errors of a type named in the declaration, and Swift 5.9, which the
package is for as well, cannot name one. So the copies get it: everything here throws RawEditError.
"""
import os
import re
import sys

sources, out = sys.argv[1:3]
here = os.path.dirname(os.path.abspath(__file__))
os.makedirs(out, exist_ok=True)
for old in os.listdir(out):
	if old.endswith(".swift"):
		os.remove(f"{out}/{old}")
files = [f"{here}/Trial.swift"]
for target in ("RawEditText", "RawEditHighlight", "RawEditEditor", "RawEditPage"):
	for folder, _, names in os.walk(f"{sources}/{target}"):
		files += [f"{folder}/{name}" for name in names if name.endswith(".swift")]
for path in files:
	name = os.path.basename(path)
	assert not os.path.exists(f"{out}/{name}"), f"two files are called {name}"
	with open(path, encoding="utf-8") as file:
		text = file.read()
	# Not inside of a string: these are also words that the colours know.
	text = re.sub(
		r'"(?:\\.|[^"\\\n])*"|\brethrows\b|\bthrows\b(?!\()',
		lambda found: found[0] if found[0].startswith('"') else "throws(RawEditError)", text)
	if "(any Error)?" in text:  # an error that is caught and passed on
		text = text.replace("(any Error)?", "RawEditError?").replace("do {", "do throws(RawEditError) {")
	with open(f"{out}/{name}", "w", encoding="utf-8") as file:
		file.write(text)
