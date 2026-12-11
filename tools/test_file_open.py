import tempfile, unittest
from pathlib import Path
from core import file_open

class T(unittest.TestCase):
    def test_resolve(self):
        with tempfile.TemporaryDirectory() as d:
            b=Path(d); (b/"Desktop").mkdir(); (b/"Desktop"/"Zeta Notes_2031").mkdir()
            (b/"Desktop"/"report.pdf").write_text("x")
            import unittest.mock as m
            with m.patch.object(Path,"home",return_value=b):
                self.assertEqual(len(file_open.resolve("zeta notes 2031 folder")),1)
                self.assertEqual(len(file_open.resolve("report")),1)
                self.assertEqual(file_open.resolve("nothing here"),[])
if __name__=="__main__": unittest.main()
