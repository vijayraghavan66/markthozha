import re, sys, pathlib
src = pathlib.Path(__file__).resolve().parents[2] / "Sources/ThozhaPreview/BrowserObserver.swift"
m = re.search(r'static let source = #"""\n(.*?)\n    """#', src.read_text(), re.S)
sys.stdout.write(m.group(1))
