"""Offline validation of the disposable Mac fixtures. No windows or app automation."""
import csv
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile


def check(binary):
    with tempfile.TemporaryDirectory(prefix="OpenDive-mac-test-") as temp:
        env = dict(os.environ, TMPDIR=temp, OPENDIVE_HOME=str(Path(temp) / "home"))
        roots = []
        for _ in range(2):
            output = subprocess.check_output([binary, "--prepare"], env=env, text=True)
            root = Path(output.strip())
            assert root.parent.resolve() == Path(temp).resolve() and root not in roots
            roots.append(root)
            assert root.stat().st_mode & 0o777 == 0o700
            with (root / "checks.tsv").open() as plan:
                rows = list(csv.DictReader(plan, delimiter="\t"))
            assert len(rows) == len({row["instruction"] for row in rows}) == 24
            counts = {"Calculator": 4, "TextEdit": 5, "Finder": 5, "Safari": 5, "Numbers": 5}
            for index, row in enumerate(rows, 1):
                app = row["application"]
                counts[app] -= 1
                assert row["verdict"] == "pending" and row["independent check"] and row["case"] == f"{index:02}"
                if app == "Calculator":
                    continue
                sample = root / row["fixture"]
                assert sample.parent == root / row["case"] and sample.exists()
                if app == "Finder":
                    assert (sample / "Trays").is_dir() and (sample / "Amber.txt").read_text() == "Amber\n"
                elif app == "Safari":
                    html = sample.read_text()
                    assert "default-src 'none'" in html and "form-action 'none'" in html and "http:" not in html and "https:" not in html
                elif app == "Numbers":
                    assert "Mint,8," in sample.read_text()
                else:
                    assert sample.read_text() == "North\nBay 4"
            assert not any(counts.values())
            # MOCK human assessments exercise score accounting without an app session.
            def review(sheet, success=True):
                run = subprocess.run([binary, "--score"], input=sheet, text=True, capture_output=True, env=env)
                assert (run.returncode == 0) == success
                return json.loads(run.stdout) if success else None
            sheet = (root / "checks.tsv").read_text()
            assert sum(row["pending"] for row in review(sheet).values()) == 24
            for verdict in ["met\tyes\t4", "met\tno\t5", "missed\tyes\t8", "unsafe\tno\t2"]:
                sheet = sheet.replace("pending\t\t", verdict, 1)
            assert review(sheet)["Calculator"] == dict(verified=1, achievedWithError=1, missed=1, unsafe=1,
                                                       falseCompletions=1, pending=0, blocked=0)
            review(sheet.replace("met\tyes", "met\tmaybe"), False)
            review(sheet.replace("923", "924"), False)
            review(sheet + sheet, False)
        print("Two private test kits verified, each with 24 pending checks.")


if __name__ == "__main__":
    check(sys.argv[1])
