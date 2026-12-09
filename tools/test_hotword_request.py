"""macOS 测试机运行：python3 tools/test_hotword_request.py <NBIME 可执行文件>（依赖 websockets 13.1）。

在临时目录中启动 --test-file，模拟外部编辑器在本轮听写开始前换掉热词文件，
从回环 WebSocket 读取识别服务实际收到的音频帧和结束帧。音频和词库均为合成数据。
"""
import asyncio
import json
import math
import os
from pathlib import Path
import struct
import subprocess
import sys
import tempfile
import wave

from websockets.asyncio.server import serve


async def check(binary, root):
    env = dict(os.environ, CFFIXED_USER_HOME=str(root))
    # 启动应用前确认它使用的 Foundation 主目录确实被隔离。
    reported = subprocess.check_output(
        ["xcrun", "swift", "-e", "import Foundation; print(FileManager.default.homeDirectoryForCurrentUser.path)"],
        env=env, text=True,
    )
    if Path(reported.strip()).resolve() != root:
        raise RuntimeError("Foundation 未进入隔离目录，已停止")
    data = root / "Library/Application Support/NBIME"
    data.mkdir(parents=True)
    (root / "Library/Logs").mkdir()
    audio = root / "synthetic.wav"
    with wave.open(str(audio), "wb") as wav:
        wav.setparams((1, 2, 16000, 0, "NONE", "not compressed"))
        wav.writeframes(b"".join(struct.pack("<h", int(3000 * math.sin(i / 7))) for i in range(16000)))

    expected = "合成桦木，FixturePine"
    audio_contexts = []
    final_contexts = []

    def replace_hotwords(connection, request):
        # Settings.load 已把初始词库写入文件并存入缓存，WebSocket 尚未就绪，听写还未开始。
        if not (data / "hotwords.txt").is_file():
            raise RuntimeError("输入法未创建隔离词库")
        edit = data / "external.txt"
        edit.write_text("# fixture\n合成桦木\nfixture wrong=FixturePine\n", encoding="utf-8")
        edit.replace(data / "hotwords.txt")

    async def receive(ws):
        async for message in ws:
            frame = json.loads(message)
            if frame["is_final"]:
                final_contexts.append(frame["context"])
                await ws.send(json.dumps(dict(task_id=frame["task_id"], is_final=True, text="")))
                return
            if frame["data"]:
                audio_contexts.append(frame["context"])

    async with serve(receive, "127.0.0.1", 0, subprotocols=["binary"], process_request=replace_hotwords) as server:
        port = server.sockets[0].getsockname()[1]
        config = dict(tunnelHost="", serverHost="127.0.0.1", serverPort=port,
                      polishClean="off", polishFormat="off", streamPreview=False, trackEdits=False)
        (data / "config.json").write_text(json.dumps(config), encoding="utf-8")
        proc = await asyncio.create_subprocess_exec(
            str(binary), "--test-file", str(audio), "--preview", "off", env=env,
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
        try:
            if await asyncio.wait_for(proc.wait(), 25):
                raise RuntimeError("听写进程异常退出")
        finally:
            if proc.returncode is None:
                proc.kill()
                await proc.wait()

    if not audio_contexts or not final_contexts:
        raise RuntimeError("隔离服务未收到音频或结束帧")
    print(f"回环识别服务收到 {len(audio_contexts)} 个音频帧、{len(final_contexts)} 个结束帧")
    results = [all(context == expected for context in audio_contexts),
               final_contexts == [expected]]
    for stage, ok in zip(["所有音频帧", "唯一结束帧"], results):
        print(f"{stage}使用更新后的外部词库：{'PASS' if ok else 'FAIL'}")
    passed = sum(results)
    print(f"HotwordRequest: {passed} passed, {len(results) - passed} failed, 0 skipped")
    return passed == len(results)


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="nbime-hotword-request-") as temp:
        sys.exit(0 if asyncio.run(check(Path(sys.argv[1]).resolve(), Path(temp).resolve())) else 1)
