"""Unit tests for mineru_local.core. Run: python -m unittest discover -s tests"""
import json
import sys
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(REPO))

from mineru_local import core  # noqa: E402

REFERENCE_CONFIG = """model:
  source: huggingface
  small_backend: torch
  vlm:
    engine: lmdeploy
"""


class SayTest(unittest.TestCase):
    def test_say_survives_a_console_that_cant_show_progress_bar_characters(self):
        # The installer pipes our output through PowerShell, where Python writes cp1252; a log tail
        # with tqdm's block characters must not turn a step's fix into a traceback.
        import subprocess
        env = {**__import__("os").environ, "PYTHONIOENCODING": "cp1252", "PYTHONPATH": str(REPO)}
        r = subprocess.run([sys.executable, "-P", "-c", "from mineru_local import core; core.say('50%|█▌ | 3/6')"],
                           capture_output=True, env=env)
        self.assertEqual(r.returncode, 0, r.stderr.decode(errors="replace"))
        self.assertIn(b"50%|", r.stdout)


class YamlTest(unittest.TestCase):
    def test_nvidia_recipe_config_matches_the_reference_install(self):
        recipe = core.load_recipe(REPO, "windows-nvidia")
        self.assertEqual(core.to_yaml(recipe["mineru_config"]), REFERENCE_CONFIG)

    def test_scalars_are_written_plainly(self):
        self.assertEqual(core.to_yaml({"a": True, "b": 3, "c": "x"}), "a: true\nb: 3\nc: x\n")


class RecipeTest(unittest.TestCase):
    def test_every_recipe_in_the_repo_loads(self):
        for f in (REPO / "recipes").glob("*.json"):
            core.load_recipe(REPO, f.stem)

    def test_a_recipe_missing_a_key_is_rejected_by_name(self):
        with tempfile.TemporaryDirectory() as d:
            (Path(d) / "recipes").mkdir()
            (Path(d) / "recipes" / "bad.json").write_text(json.dumps({"id": "bad"}), encoding="utf-8")
            with self.assertRaisesRegex(ValueError, "lock"):
                core.load_recipe(Path(d), "bad")


class LayoutTest(unittest.TestCase):
    def test_nvidia_env_pins_the_chosen_gpu_in_pci_order(self):
        env = core.Layout(Path("C:/x")).extra_env(1)
        self.assertEqual(env["CUDA_VISIBLE_DEVICES"], "1")
        self.assertEqual(env["CUDA_DEVICE_ORDER"], "PCI_BUS_ID")
        self.assertEqual(Path(env["MINERU_HOME"]), Path("C:/x/data/mineru"))

    def test_no_gpu_index_leaves_cuda_alone(self):
        self.assertNotIn("CUDA_VISIBLE_DEVICES", core.Layout(Path("C:/x")).extra_env(None))


class SmokeTest(unittest.TestCase):
    def test_output_with_the_table_and_the_equation_passes(self):
        core.check_smoke_output("The energy relation is $E = mc^2$ ...<td>Apple</td><td>3</td>")

    def test_empty_output_fails(self):
        with self.assertRaises(core.StepError):
            core.check_smoke_output("")

    def test_output_without_the_table_fails(self):
        with self.assertRaises(core.StepError):
            core.check_smoke_output("The energy relation is $E = mc^2$")


class HardwareInfoTest(unittest.TestCase):
    INFO = {"runtimes": [
        {"name": "torch", "status": "ok", "data": {"backends": {
            "cuda": {"available": True, "devices": [{"name": "RTX"}]},
            "mps": {"available": True},
        }}},
        {"name": "llama-cpp", "status": "ok", "data": {"devices": [
            {"description": "Intel(R) Iris(R) Xe Graphics", "backend": "vulkan"}]}},
        {"name": "mlx-vlm", "status": "ok", "data": {"version": "0.7.12"}},
    ]}
    MAC_LLAMA_INFO = {"runtimes": [
        {"name": "llama-cpp", "status": "ok", "data": {"backend": "platform_native"}},
    ]}

    def test_cuda_available_is_read(self):
        self.assertEqual(core.cuda_device_names(self.INFO), ["RTX"])

    def test_vulkan_devices_are_read(self):
        self.assertEqual(core.vulkan_device_names(self.INFO), ["Intel(R) Iris(R) Xe Graphics"])

    def test_mps_available_is_read(self):
        self.assertTrue(core.mps_available(self.INFO))
        self.assertFalse(core.mps_available({"runtimes": []}))

    def test_mlx_vlm_version_is_read(self):
        self.assertEqual(core.mlx_vlm_version(self.INFO), "0.7.12")
        self.assertIsNone(core.mlx_vlm_version({"runtimes": []}))

    def test_llama_cpp_native_ok_is_read(self):
        self.assertTrue(core.llama_cpp_native_ok(self.MAC_LLAMA_INFO))
        self.assertFalse(core.llama_cpp_native_ok({"runtimes": []}))

    def test_missing_runtime_gives_no_devices(self):
        self.assertEqual(core.vulkan_device_names({"runtimes": []}), [])


class ResumeTest(unittest.TestCase):
    def test_finished_steps_are_skipped_and_new_ones_recorded(self):
        ran = []
        steps = [core.Step("a", "first", lambda ctx: ran.append("a")),
                 core.Step("b", "second", lambda ctx: ran.append("b"))]
        with tempfile.TemporaryDirectory() as d:
            layout = core.Layout(Path(d))
            core.save_state(layout, {"recipe": "windows-nvidia", "gpu_index": 0, "done": ["a"]})
            code = core.run_install(layout, recipe={}, log=Path(d) / "log.txt", steps=steps)
            self.assertEqual(code, 0)
            self.assertEqual(ran, ["b"])
            self.assertEqual(core.load_state(layout)["done"], ["a", "b"])

    def test_a_failing_step_stops_the_install_and_is_not_recorded(self):
        def boom(ctx):
            raise core.StepError("broke", "fix it")
        steps = [core.Step("a", "first", boom), core.Step("b", "second", lambda ctx: None)]
        with tempfile.TemporaryDirectory() as d:
            layout = core.Layout(Path(d))
            core.save_state(layout, {"recipe": "r", "gpu_index": None, "done": []})
            code = core.run_install(layout, recipe={}, log=Path(d) / "log.txt", steps=steps)
            self.assertEqual(code, 1)
            self.assertEqual(core.load_state(layout)["done"], [])

    def test_state_written_by_windows_powershell_with_a_bom_still_loads(self):
        with tempfile.TemporaryDirectory() as d:
            layout = core.Layout(Path(d))
            layout.state_file.write_bytes(b"\xef\xbb\xbf" + json.dumps({"done": []}).encode())
            self.assertEqual(core.load_state(layout), {"done": []})



class ConfigTest(unittest.TestCase):
    def test_upgrade_keeps_a_model_source_the_user_changed(self):
        recipe = core.load_recipe(REPO, "windows-nvidia")
        with tempfile.TemporaryDirectory() as d:
            layout = core.Layout(Path(d))
            layout.data_mineru.mkdir(parents=True)
            cfg = layout.data_mineru / "config.yaml"
            cfg.write_text("model:\n  source: modelscope\n  small_backend: auto\n", encoding="utf-8")
            core.step_config(core.Ctx(layout, recipe, {}, Path(d) / "log.txt"))
            text = cfg.read_text(encoding="utf-8")
            self.assertIn("source: modelscope", text)
            self.assertIn("small_backend: torch", text)  # the rest follows the setup
            self.assertEqual(recipe["mineru_config"]["model"]["source"], "huggingface")  # recipe untouched


class ModelSourceTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.layout = core.Layout(Path(self.tmp.name))
        self.recipe = core.load_recipe(REPO, "windows-nvidia")
        self.cfg = self.layout.data_mineru / "config.yaml"

    def tearDown(self):
        self.tmp.cleanup()

    def ctx(self, state):
        return core.Ctx(self.layout, self.recipe, state, Path(self.tmp.name) / "log.txt")

    def test_config_uses_modelscope_when_the_installer_found_hugging_face_unreachable(self):
        self.layout.data_mineru.mkdir(parents=True)
        self.cfg.write_text("model:\n  source: huggingface\n", encoding="utf-8")
        core.step_config(self.ctx({"model_source": "modelscope"}))
        self.assertIn("source: modelscope", self.cfg.read_text(encoding="utf-8"))

    def test_models_download_falls_back_to_modelscope_when_hugging_face_fails(self):
        calls = []

        def fake_run(ctx, args, what, fix="", heartbeat=60):
            source = "modelscope" if "source: modelscope" in self.cfg.read_text(encoding="utf-8") else "huggingface"
            calls.append((args[1:3], source))
            if args[1:3] == ["models", "download"] and source == "huggingface":
                raise core.StepError("connection reset", fix)
            return ""

        state = {}
        core.step_config(self.ctx(state))
        real_run, core.run = core.run, fake_run
        try:
            core.step_models(self.ctx(state))
        finally:
            core.run = real_run
        self.assertEqual(calls, [(["models", "download"], "huggingface"), (["models", "download"], "modelscope"),
                                 (["models", "verify"], "modelscope")])
        self.assertEqual(state["model_source"], "modelscope")

    def test_models_download_failing_on_modelscope_too_reports_both(self):
        def fake_run(ctx, args, what, fix="", heartbeat=60):
            raise core.StepError("no route", fix)

        state = {}
        core.step_config(self.ctx(state))
        real_run, core.run = core.run, fake_run
        try:
            with self.assertRaises(core.StepError) as e:
                core.step_models(self.ctx(state))
        finally:
            core.run = real_run
        self.assertIn("ModelScope", e.exception.fix)

    def test_modelscope_keeps_its_cache_inside_the_install(self):
        env = core.Layout(Path("C:/x")).extra_env(None)
        self.assertTrue(env["MODELSCOPE_CACHE"].startswith(str(Path("C:/x"))))

if __name__ == "__main__":
    unittest.main()
