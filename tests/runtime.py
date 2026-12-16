"""Run selected integration tests from the pinned Pinguin source in private Linux roots."""
from concurrent.futures import ThreadPoolExecutor
import hashlib
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

from launch.run import ENGINE, FEX, NATIVE_CACHE, QEMU, ROOT, SYSROOT

CASES = {
    "run.RunTests": [
        "runner_releases_host_resources_after_success_and_load_failure",
        "signal_session_ends_one_run_and_its_children",
    ],
    "bash.BashTests": [
        "parent_polls_an_independent_stream_between_fork_replies",
        "signal_releases_a_worker_while_its_parent_polls_a_server",
        "polling_worker_waits_while_its_launcher_opens_a_server_connection",
        "polling_worker_waits_for_its_launchers_slow_server",
        "polling_worker_waits_while_the_launchers_server_closes",
        "epoll_worker_waits_while_its_launcher_reads_a_server_reply",
        "select_worker_waits_while_its_launcher_polls_a_server_and_another_fd",
        "signal_ends_a_polling_worker_while_its_launcher_waits_for_a_server",
        "epoll_reply_with_a_second_child_thread",
        "a_turn_thread_waits_before_it_answers",
        "a_launcher_waits_for_its_worker_while_its_thread_answers",
        "a_turn_thread_never_writes_the_childs_memory",
        "renderer_waits_for_a_live_browser_after_the_launcher_reply",
        "only_the_frozen_parent_can_answer_after_startup",
        "repeated_fork_replies_keep_private_and_shared_pages_separate",
    ],
    "jit.NativeJitTests": ["contract_while_the_cache_resets", "exit_while_a_thread_spins_in_code_memory"],
    "devices.DeviceTests": ["controller_and_audio"],
    "fs.FilesystemTests": ["realpath_walks_proc_links"],
    "signals.SignalTests": [
        "an_unaligned_access_the_handler_leaves_is_named",
        "an_unaligned_access_ending_the_process_from_its_handler_is_named",
    ],
    "ipc.IpcTests": ["sysv_semaphores_and_shared_memory", "sysv_detach_preserves_replaced_pages"],
    "x86.X86Tests": ["i386_sysv_images_share_live_pages_until_last_detach"],
    "mm.MemoryTests": [
        "guest_ram_reports_use_the_host_budget",
        "fast_growth_sends_new_memory_to_the_file_early",
        "large_heap_before_a_burst_does_not_charge_the_whole_limit",
        "madvise_dontneed_gives_private_memory_back",
    ],
    "x11.ResizeTests": ["resize_keeps_refresh_rate"],
    "vk.VulkanTests": [
        "repeated_texture_cleanup_after_device_oom",
        "guest_exit_reclaims_only_its_own_vulkan_objects",
        "sdl_gpu_frames_go_to_the_app",
        "opengl_depth_test_works",
        "core_vertex_offsets_are_not_client_pointers",
        "sample_glyphs_between_partial_atlas_updates",
        "texture_uploads_recycle_staging_before_the_first_draw",
        "the_last_frame_shown_from_the_gpu_is_in_the_x_window_too",
    ],
}

# These FEX tests set the simulated page size internally.
PHONE_CASES = {
    "x86.X86Tests": [
        "sibling_fork_with_native_fex_code_pages",
        "renderer_epoll_thread_releases_its_parent",
        "shared_surfaces_stay_live_across_a_renderer_reply",
        "i386_unaligned_atomics_are_repaired",
    ],
}


def digest(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def prepare(work, source, root, revision, env, log, engine):
    def run(*cmd, cwd=work):
        subprocess.run(cmd, check=True, env=env, cwd=cwd, stdout=log, stderr=subprocess.STDOUT)

    source.mkdir()
    root.mkdir()
    run("git", "-C", engine, "archive", f"--output={work / 'source.tar'}", revision)
    run("tar", "xf", "source.tar", "-C", source)
    run("cp", "-a", "--reflink=auto", "--parents", "bin", "lib", "etc", "usr",
        "opt/pinguin/Xtigervnc", "opt/pinguin/glxgears", root, cwd=ROOT)
    for path in ["tmp/.X11-unix", "home/deck", "run", "var/tmp", "var/lib/xkb", "dev", "proc", "sys"]:
        (root / path).mkdir(parents=True, exist_ok=True)
    mesa = root / "opt/pinguin/mesa"
    archive = Path(env.get("PINGUIN_MESA_ARCHIVE", NATIVE_CACHE / "mesa-pinguin-release.tar")).resolve()
    mesa.mkdir()
    print("Mesa SHA256", digest(archive), file=log, flush=True)
    print(subprocess.check_output([QEMU, "--version"], env=env, text=True).splitlines()[0], file=log, flush=True)
    run("tar", "xf", archive, "-C", mesa)
    for lib in sorted((mesa / "lib").glob("libgallium-*.so")):
        print(lib.name, digest(lib), file=log, flush=True)
    run("make", "-s", "-j2", "all", "build/linux/translation-index", cwd=source)
    count = sum(len(re.findall(r"^PINGUIN_TEST\(", path.read_text(), re.M))
                for path in (source / "tests/unit").glob("*.c"))
    if not count:
        raise ValueError("No Pinguin unit tests found")
    return count


def worker_env(work):
    return dict(os.environ, PINGUIN_ROOT=str(work / "root"), PINGUIN_FEX=str(FEX.resolve()), LP_NUM_THREADS="2",
                XDG_CACHE_HOME=str(work / "cache"), TMPDIR=str(work))


def run_checks(report, work, size, unit_count, suites):
    source = work / "src"
    env = worker_env(work)
    env["PINGUIN_NATIVE_PAGE_SIZE"] = str(1024 * size)
    suffix = f"-{size}k"
    if unit_count:
        report.run("units" + suffix, ["make", "-s", "check", "T="], cwd=source, env=env,
                   pattern=rf"\b{unit_count} run, 0 failed")
        run_translation(report, source, env, size)
    for suite in suites:
        cases = CASES[suite] + (PHONE_CASES.get(suite, []) if size == 16 else [])
        names = [f"test_native_{suite}.test_{case}" for case in cases]
        report.run(suite.split(".")[0] + suffix, [sys.executable, "-B", "-m", "unittest", "-v", *names],
                   cwd=source / "tests", env=env, pattern=rf"Ran {len(names)} tests? in ", required=len(names))


def run_translation(report, source, env, size):
    report.run(f"translation-{size}k",
               [QEMU, "-L", SYSROOT / "usr/aarch64-linux-gnu", "build/linux/translation-index"],
               cwd=source, env=dict(env, PINGUIN_NATIVE_PAGE_SIZE=str(1024 * size)),
               pattern=r"blocks 315000 probes 2520000 time [\d.]+ sec resets \d+")


def translation(report, revision, engine=ENGINE):
    """Only the translation index timings, which no Pinguin workflow runs: no guest root, FEX or Mesa."""
    with tempfile.TemporaryDirectory(prefix="md-") as directory:
        work = Path(directory)
        source = work / "src"
        source.mkdir()
        with (report.out / "translation-build.log").open("w") as log:
            for cmd, cwd in ((["git", "-C", engine, "archive", f"--output={work / 'source.tar'}", revision], work),
                             (["tar", "xf", work / "source.tar", "-C", source], work),
                             (["make", "-s", "-j2", "build/linux/translation-index"], source)):
                subprocess.run(cmd, check=True, cwd=cwd, stdout=log, stderr=subprocess.STDOUT)
            print(subprocess.check_output([QEMU, "--version"], text=True).splitlines()[0], file=log, flush=True)
        for size in (4, 16):
            run_translation(report, source, dict(os.environ, TMPDIR=str(work)), size)


def partitions(workers):
    if workers < 3:
        return [[(size, True, list(CASES))] for size in (4, 16)]
    # The two Vulkan suites take about as long as all other checks at one page size.
    gpu = [suite for suite in CASES if suite.startswith("vk.")]
    cpu = [suite for suite in CASES if suite not in gpu]
    return [[(16, True, cpu)], [(4, True, cpu)], [(size, False, gpu) for size in (4, 16)]]


def runtime(report, revision, workers=1, engine=ENGINE):
    with tempfile.TemporaryDirectory(prefix="md-") as directory:
        batches = partitions(workers)
        paths = [Path(directory) / str(i) for i in range(min(workers, len(batches)))]
        work = paths[0]
        work.mkdir()
        source, root = work / "src", work / "root"
        with (report.out / "runtime-build.log").open("w") as log:
            unit_count = prepare(work, source, root, revision, worker_env(work), log, engine)
            for other in paths[1:]:
                # Suites install guest fixtures and build additional targets in their source tree.
                other.mkdir()
                subprocess.run(["cp", "-a", "--reflink=auto", source, root, other],
                               check=True, stdout=log, stderr=subprocess.STDOUT)

        def run_batch(path, batch):
            for size, base, suites in batch:
                run_checks(report, path, size, unit_count if base else None, suites)

        if workers == 1:
            for batch in batches:
                run_batch(work, batch)
        else:
            with ThreadPoolExecutor(max_workers=len(paths)) as pool:
                list(pool.map(run_batch, paths, batches))
