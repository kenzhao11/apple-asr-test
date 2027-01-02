package com.kenzhao.facetranslate.test

import android.Manifest
import android.content.pm.PackageManager
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import android.os.Bundle
import android.os.Debug
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.k2fsa.sherpa.onnx.WaveReader
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.io.File

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContent { E2ERoot() }
    }

    @Composable
    private fun E2ERoot() {
        var tab by remember { mutableIntStateOf(0) }
        var method by remember { mutableStateOf(DEFAULT_ENGINE) }
        var busy by remember { mutableStateOf(false) }
        var csv by remember { mutableStateOf("") }
        var tag by remember { mutableStateOf("") }
        var status by remember { mutableStateOf("就绪") }
        var errors by remember { mutableStateOf("") }
        val scope = rememberCoroutineScope()
        val runner = remember { E2ERunner(this, scope) }
        DisposableEffect(runner) { onDispose { runner.close() } }
        MaterialTheme {
            Column(Modifier.fillMaxSize().systemBarsPadding().imePadding()) {
                TabRow(tab) {
                    listOf("实时样机", "批量识别").forEachIndexed { index, title ->
                        Tab(tab == index, { tab = index }, enabled = !busy && !runner.busy, text = { Text(title) })
                    }
                }
                if (tab == 0) {
                    Realtime(runner)
                } else Column(Modifier.verticalScroll(rememberScrollState()).padding(16.dp)) {
                    Row {
                        for (option in listOf("NANO", "SV")) {
                            RadioButton(method == option, { method = option }, enabled = !busy)
                            Text(if (option == "NANO") "Nano" else "SenseVoice", Modifier.padding(top = 12.dp))
                        }
                    }
                    Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                        Button(enabled = !busy, onClick = {
                            busy = true
                            csv = ""
                            errors = ""
                            status = "加载模型"
                            tag = "android_batch_${method}_" + timestamp()
                            scope.launch {
                                try {
                                    csv = withContext(Dispatchers.IO) {
                                        batch(SherpaAsrEngine(this@MainActivity, method), method,
                                            { readRecording(it) }, ::pss) { message ->
                                            runOnUiThread {
                                                status = message
                                                if (!message.contains("/60 ")) errors += "$message\n"
                                            }
                                        }
                                    }
                                    status = if (errors.isEmpty()) "完成 60/60" else "有错误，详见日志"
                                } catch (e: Throwable) {
                                    status = e.toString()
                                    errors += status
                                } finally {
                                    busy = false
                                }
                            }
                        }) { Text("开始") }
                        OutlinedButton(enabled = !busy && csv.isNotEmpty(), onClick = {
                            busy = true
                            scope.launch {
                                try {
                                    withContext(Dispatchers.IO) { upload(tag, "$tag.csv", csv.toByteArray()) }
                                    status = "上传完成 $tag"
                                } catch (e: Exception) {
                                    status = e.toString()
                                    errors += status
                                } finally {
                                    busy = false
                                }
                            }
                        }) { Text("上传") }
                    }
                    OutlinedButton(enabled = !busy, onClick = {
                        busy = true
                        csv = ""
                        errors = ""
                        status = "准备 diag 文件"
                        var csvName = ""
                        scope.launch {
                            try {
                                val root = checkNotNull(getExternalFilesDir(null)) { "外部应用目录不可用" }
                                val output = File(root, "diag_" + timestamp() + ".csv")
                                csvName = output.name
                                val folder = getExternalFilesDir("diag")
                                val files = folder?.listFiles { file -> file.isFile && file.extension.equals("wav", true) }
                                    ?.sortedBy { it.name } ?: emptyList()
                                if (files.isEmpty()) {
                                    status = "diag 文件夹没有 WAV 文件"
                                    return@launch
                                }
                                withContext(Dispatchers.IO) {
                                    runDiagRecognition(files, output,
                                        { tokens -> SherpaAsrEngine(this@MainActivity, "NANO", tokens) },
                                        ::readDiagWave) { config, current, total, file ->
                                        runOnUiThread { status = config + " " + current + "/" + total + " " + file.name }
                                    }
                                }
                                tag = output.name.removeSuffix(".csv")
                                csv = withContext(Dispatchers.IO) { output.readText(Charsets.UTF_8) }
                                status = "完成 " + output.name
                            } catch (error: Throwable) {
                                status = csvName + " " + error
                                errors = status
                            } finally {
                                busy = false
                            }
                        }
                    }) { Text("识别 diag 文件夹") }
                    OutlinedButton(enabled = !busy, onClick = {
                        busy = true
                        csv = ""
                        errors = ""
                        status = "准备 xcheck 文件"
                        scope.launch {
                            try {
                                val root = checkNotNull(getExternalFilesDir(null)) { "外部应用目录不可用" }
                                val files = withContext(Dispatchers.IO) { xcheckWavFiles(getExternalFilesDir("xcheck")) }
                                if (files.isEmpty()) {
                                    status = "xcheck 文件夹没有 WAV 文件"
                                    return@launch
                                }
                                val output = File(root, "xcheck_" + timestamp() + ".csv")
                                withContext(Dispatchers.IO) {
                                    runXcheckBatch(files, output,
                                        SherpaAsrEngine(this@MainActivity, "NANO"),
                                        SherpaAsrEngine(this@MainActivity, "SV")) { current, total, file ->
                                        runOnUiThread { status = "$current/$total ${file.name}" }
                                    }
                                }
                                status = "完成 " + output.name
                            } catch (error: CancellationException) {
                                throw error
                            } catch (error: Throwable) {
                                status = "交叉核对失败"
                                errors = error.toString()
                            } finally {
                                busy = false
                            }
                        }
                    }) { Text("交叉核对 xcheck 文件夹") }
                    Text(status)
                    Text(errors)
                    Text(csv, style = MaterialTheme.typography.bodySmall)
                }
            }
        }
    }

    @Composable
    private fun Realtime(runner: E2ERunner) {
        val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
            if (granted) runner.start(false) else runner.fail("麦克风权限未授权")
        }
        Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Text("面对面中英互译 · 实时样机", style = MaterialTheme.typography.titleLarge)
            Text("麦克风模式")
            Row(Modifier.horizontalScroll(rememberScrollState()), horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                for (mode in listOf("measurement", "default", "voiceChat")) {
                    FilterChip(runner.mode == mode, { runner.mode = mode }, { Text(mode) }, enabled = !runner.busy)
                }
            }
            Text("静音")
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                for (ms in listOf(600, 800, 1000)) {
                    FilterChip(runner.silence == ms, { runner.silence = ms }, { Text("${ms}ms") }, enabled = !runner.busy)
                }
            }
            OutlinedTextField(runner.relay, { runner.relay = it }, Modifier.fillMaxWidth(),
                label = { Text("中转地址") }, singleLine = true, enabled = !runner.busy)
            Row(verticalAlignment = androidx.compose.ui.Alignment.CenterVertically) {
                Checkbox(runner.readAloud, { runner.readAloud = it }, enabled = !runner.busy)
                Text("朗读译文")
            }
            Row(verticalAlignment = androidx.compose.ui.Alignment.CenterVertically) {
                Checkbox(runner.keepListening, { runner.keepListening = it }, enabled = !runner.busy)
                Text("朗读时继续收音")
            }
            Text("朗读通道")
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                for (route in listOf("媒体", "通话")) {
                    FilterChip(runner.ttsRoute == route, { runner.ttsRoute = route }, { Text(route) }, enabled = !runner.busy)
                }
            }
            OutlinedButton(runner::speechTest, enabled = !runner.busy) { Text("朗读测试") }
            OutlinedButton({ runner.start(true) }, enabled = !runner.busy) { Text("用录音文件测试") }
            Button(onClick = {
                val mic = Manifest.permission.RECORD_AUDIO
                when {
                    runner.running -> runner.stop()
                    checkSelfPermission(mic) == PackageManager.PERMISSION_GRANTED -> runner.start(false)
                    else -> permission.launch(mic)
                }
            }, enabled = !runner.processing && !runner.speechTesting) {
                Text(if (runner.running) "停止并处理队列" else "开始")
            }
            Text(runner.status)
            Text("原文")
            Text(runner.transcript)
            Text("译文")
            Text(runner.translation, style = MaterialTheme.typography.titleLarge)
            OutlinedButton(runner::uploadResults, enabled = !runner.busy && runner.canUpload) { Text("上传 CSV + WAV ZIP") }
            Text("最近分段（最多 20）")
            if (runner.rows.isEmpty()) Text("暂无分段")
            for (row in runner.rows) Text(row)
            Text(runner.log, style = MaterialTheme.typography.bodySmall)
        }
    }

    fun readRecording(name: String): FloatArray {
        val wave = WaveReader.readWave(assets, "recordings/$name")
        check(wave.sampleRate == 16000 && wave.samples.isNotEmpty()) { "无法读取 $name" }
        return wave.samples
    }
}

fun timestamp() = SimpleDateFormat("yyyyMMdd-HHmmss", Locale.US).format(Date())
fun pss() = Debug.getPss() / 1024.0
