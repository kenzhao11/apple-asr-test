package com.kenzhao.facetranslate.test

import android.os.Bundle
import android.os.Debug
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.k2fsa.sherpa.onnx.WaveReader
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        setContent { BatchRecognitionScreen() }
    }

    @Composable
    private fun BatchRecognitionScreen() {
        var tab by remember { mutableIntStateOf(1) }
        var method by remember { mutableStateOf(DEFAULT_ENGINE) }
        var busy by remember { mutableStateOf(false) }
        var csv by remember { mutableStateOf("") }
        var tag by remember { mutableStateOf("") }
        var status by remember { mutableStateOf("就绪") }
        var errors by remember { mutableStateOf("") }
        val scope = rememberCoroutineScope()
        MaterialTheme {
            Column(Modifier.fillMaxSize().systemBarsPadding().imePadding()) {
                TabRow(tab) {
                    listOf("实时样机", "批量识别").forEachIndexed { index, title ->
                        Tab(tab == index, { tab = index }, enabled = !busy, text = { Text(title) })
                    }
                }
                if (tab == 0) {
                    Text("请切换到批量识别进行取证")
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
                    Text(status)
                    Text(errors)
                    Text(csv, style = MaterialTheme.typography.bodySmall)
                }
            }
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
