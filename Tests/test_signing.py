"""Exercise signing safeguards offline, without a developer account or keychain."""

import os
from pathlib import Path
import plistlib
from subprocess import CompletedProcess
import tempfile
import unittest
from unittest.mock import patch

from Scripts import notarize


class SigningTests(unittest.TestCase):
    @patch.dict(os.environ, {}, clear=True)
    @patch("Scripts.notarize.subprocess.check_output")
    def test_team_selection(self, identities):
        identities.return_value = (
            '1) ABC "Apple Development: Example (0000000000)"\n'
            '2) DEF "Apple Distribution: Example (1111111111)"\n'
            '3) GHI "Developer ID Application: Example (1111111111)"\n'
        )
        self.assertEqual(notarize.team_id(), "1111111111")
        identities.return_value += '4) XYZ "Apple Distribution: Other (2222222222)"\n'
        with self.assertRaisesRegex(SystemExit, "DEVELOPMENT_TEAM"):
            notarize.team_id()
        os.environ["DEVELOPMENT_TEAM"] = "2222222222"
        self.assertEqual(notarize.team_id(), "2222222222")

    @patch("Scripts.notarize.subprocess.run")
    def test_direct_distribution_and_archive_contents(self, run):
        with tempfile.TemporaryDirectory() as root:
            base = Path(root)
            app = base / "OpenSkyDive.app"
            (app / "Contents").mkdir(parents=True)
            info = Path("Resources/Info.plist").read_bytes()
            (app / "Contents/Info.plist").write_bytes(info)
            (base / "unrelated.txt").write_text("must not be packaged")
            archive = base / "output/OpenSkyDive.xcarchive"
            notarize.submit(app, "1234567890", archive)
            options = plistlib.loads((archive.parent / "ExportOptions.plist").read_bytes())
            self.assertEqual(options, dict(destination="upload", method="developer-id",
                                           signingStyle="automatic", teamID="1234567890"))
            archived_info = archive / "Products/Applications/OpenSkyDive.app/Contents/Info.plist"
            self.assertEqual(archived_info.read_bytes(), info)
            self.assertFalse(list(archive.rglob("unrelated.txt")))
            run.assert_called_once()
            self.assertIn("-exportArchive", run.call_args.args[0])

    @patch("Scripts.notarize.time.sleep")
    @patch("Scripts.notarize.subprocess.run")
    def test_pending_only_retries_export(self, run, sleep):
        run.side_effect = [
            CompletedProcess([], 65, 'Archive is processing and not ready for distribution.'),
            CompletedProcess([], 0, 'Export succeeded'),
        ]
        with patch("builtins.print"):
            notarize.export(Path("archive"), Path("export"))
        sleep.assert_called_once()
        self.assertEqual(run.call_count, 2)
        for call in run.call_args_list:
            self.assertIn("-exportNotarizedApp", call.args[0])

    @patch("Scripts.notarize.time.sleep")
    @patch("Scripts.notarize.subprocess.run")
    def test_rejected_export_fails_immediately(self, run, sleep):
        run.return_value = CompletedProcess([], 65, "Rejected by Apple")
        with self.assertRaisesRegex(SystemExit, "Rejected by Apple"):
            notarize.export(Path("archive"), Path("export"))
        sleep.assert_not_called()

    @patch.dict(os.environ, {"DEVELOPMENT_TEAM": "1234567890"})
    def test_resume_does_not_submit_another_build(self):
        info = Path("Resources/Info.plist").read_bytes()
        settings = plistlib.loads(info)
        version = settings["CFBundleShortVersionString"] + "-" + settings["CFBundleVersion"]
        with tempfile.TemporaryDirectory() as root, patch.object(Path, "cwd", return_value=Path(root)):
            app = Path(root) / "OpenSkyDive.app"
            (app / "Contents").mkdir(parents=True)
            (app / "Contents/Info.plist").write_bytes(info)
            archive = Path(root) / ".build/notary" / version / "OpenSkyDive.xcarchive"
            with patch("Scripts.notarize.subprocess.run"):
                notarize.submit(app, "1234567890", archive)
            with patch("Scripts.notarize.submit") as submit, patch("Scripts.notarize.export") as export:
                with self.assertRaisesRegex(SystemExit, "incomplete upload"):
                    notarize.main(app, Path(root))
                meta = plistlib.loads((archive / "Info.plist").read_bytes())
                meta["Distributions"] = [{"uploadEvent": {"state": "success"}}]
                (archive / "Info.plist").write_bytes(plistlib.dumps(meta))
                with patch("Scripts.notarize.subprocess.run") as run, patch("builtins.print"):
                    run.return_value.returncode = 0
                    notarize.main(app, Path(root))
                    export.assert_called_once_with(archive, Path(root))
                    run.return_value.returncode = 1
                    with self.assertRaisesRegex(SystemExit, "different archive"):
                        notarize.main(app, Path(root))
                submit.assert_not_called()
