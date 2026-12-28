"""Adapt the pinned official CLI into a persistent iOS library."""
from pathlib import Path
import sys

source = Path(sys.argv[1]).read_text(encoding="utf-8")
destination = Path(sys.argv[2])
core = source[:source.index("static void print_usage")]
core = core.replace('#define FUNASR_AUDIO_IMPLEMENTATION', '// Audio decoding is provided by AVFoundation.\n#define FUNASR_AUDIO_IMPLEMENTATION')
start = core.index('// any audio')
end = core.index('// ======================= kaldi')
core = core[:start] + '#include <stdexcept>\n#include <memory>\n#include <climits>\n#include "FunASRBridge.h"\n' + core[end:]
core = core.replace('exit(1);', 'throw std::runtime_error("Missing encoder tensor: " + n);')
core = core.replace('static const float LN_EPS', 'static thread_local int encoder_threads = 8;\nstatic const float LN_EPS')
core = core.replace('ggml_tensor* g(', 'ggml_backend_t backend=nullptr; ggml_backend_buffer_t weights=nullptr;\n    ggml_tensor* g(')
core = core.replace('static bool load_enc(const char*p, enc_model&m){', 'static bool load_enc(const char*p, enc_model&m, bool gpu){')
core = core.replace('gguf_init_params gp={false,&m.ctx_w}', 'gguf_init_params gp={true,&m.ctx_w}')
core = core.replace('    gguf_free(g); return true;', r'''
    auto device = ggml_backend_dev_by_type(gpu ? GGML_BACKEND_DEVICE_TYPE_GPU : GGML_BACKEND_DEVICE_TYPE_CPU);
    m.backend = ggml_backend_dev_init(device, nullptr);
    if (!m.backend) { gguf_free(g); return false; }
    m.weights = ggml_backend_alloc_ctx_tensors(m.ctx_w, m.backend);
    if (!m.weights) { gguf_free(g); return false; }
    ggml_backend_buffer_set_usage(m.weights, GGML_BACKEND_BUFFER_USAGE_WEIGHTS);
    FILE * file = fopen(p, "rb");
    if (!file) { gguf_free(g); return false; }
    std::vector<char> bytes(1024 * 1024);
    for (int i = 0; i < n; ++i) {
        auto tensor = m.t.at(gguf_get_tensor_name(g, i));
        fseek(file, gguf_get_data_offset(g) + gguf_get_tensor_offset(g, i), SEEK_SET);
        size_t offset = 0, total = ggml_nbytes(tensor);
        while (offset < total) {
            size_t size = std::min(bytes.size(), total - offset);
            if (fread(bytes.data(), 1, size, file) != size) { fclose(file); gguf_free(g); return false; }
            ggml_backend_tensor_set(tensor, bytes.data(), offset, size);
            offset += size;
        }
    }
    fclose(file);
    gguf_free(g); return true;''')
core = core.replace('ggml_backend_t be=ggml_backend_cpu_init();', 'ggml_backend_t be=ggml_backend_cpu_init();')
core = core.replace('ggml_gallocr_t ga=ggml_gallocr_new(ggml_backend_cpu_buffer_type()); ggml_gallocr_alloc_graph(ga,gf);', r'''
    ggml_backend_t backends[] = {m.backend, be};
    auto scheduler = ggml_backend_sched_new(backends, nullptr, 2, 32768, false, true);
    if (!ggml_backend_sched_alloc_graph(scheduler, gf)) {
        ggml_backend_sched_free(scheduler); ggml_free(c); ggml_backend_free(be);
        throw std::runtime_error("Encoder graph allocation failed");
    }''')
core = core.replace('ggml_backend_cpu_set_n_threads(be,8)', 'ggml_backend_cpu_set_n_threads(be,encoder_threads)')
core = core.replace('ggml_backend_graph_compute(be,gf);', '''
    if (ggml_backend_is_cpu(m.backend)) ggml_backend_cpu_set_n_threads(m.backend, encoder_threads);
    auto status = ggml_backend_sched_graph_compute(scheduler,gf);
    if (status != GGML_STATUS_SUCCESS) {
        ggml_backend_sched_free(scheduler); ggml_free(c); ggml_backend_free(be);
        throw std::runtime_error("Encoder compute failed");
    }''')
core = core.replace('ggml_gallocr_free(ga);', 'ggml_backend_sched_free(scheduler);')
core = core.replace('int r=llama_decode(ctx,b); n_past+=n; return r;', 'int r=llama_decode(ctx,b); if(r != 0) throw std::runtime_error("llama_decode failed: " + std::to_string(r)); n_past+=n; return r;')

bridge = r'''
static thread_local std::string last_error;
struct Session {
    enc_model encoder;
    llama_model * model = nullptr;
    llama_context * context = nullptr;
    llama_sampler * sampler = nullptr;
    int threads = 8;
    std::string output;
    std::string backend;
    ~Session() {
        if (sampler) llama_sampler_free(sampler);
        if (context) llama_free(context);
        if (model) llama_model_free(model);
        if (encoder.weights) ggml_backend_buffer_free(encoder.weights);
        if (encoder.ctx_w) ggml_free(encoder.ctx_w);
        if (encoder.backend) ggml_backend_free(encoder.backend);
    }
};
extern "C" const char * funasr_error() { return last_error.c_str(); }
extern "C" void funasr_destroy(void * handle) { delete static_cast<Session *>(handle); }
extern "C" const char * funasr_backend_info(void * handle) {
    return static_cast<Session *>(handle)->backend.c_str();
}
extern "C" void * funasr_create(const char * enc, const char * llm, bool gpu) {
    last_error.clear();
    try {
        ggml_time_init();
        ggml_backend_load_all();
        auto session = std::make_unique<Session>();
        ggml_backend_dev_t devices[2] = {nullptr, nullptr};
        if (gpu) {
            devices[0] = ggml_backend_dev_by_type(GGML_BACKEND_DEVICE_TYPE_GPU);
            if (!devices[0]) throw std::runtime_error("NG: Metal GPU unavailable");
        }
        if (!load_enc(enc, session->encoder, gpu)) throw std::runtime_error("Encoder load failed");
        auto mp = llama_model_default_params();
        mp.devices = devices;
        mp.n_gpu_layers = gpu ? INT_MAX : 0;
        session->model = llama_model_load_from_file(llm, mp);
        if (!session->model) throw std::runtime_error("LLM load failed");
        auto cp = llama_context_default_params();
        cp.n_ctx = 2048; cp.n_batch = 2048; cp.n_ubatch = 2048;
        if (!gpu) {
            cp.n_threads = 4; cp.n_threads_batch = 4;
            cp.offload_kqv = false; cp.op_offload = false;
        }
        session->threads = gpu ? 8 : 4;
        session->context = llama_init_from_model(session->model, cp);
        if (!session->context) throw std::runtime_error("LLM context creation failed");
        session->sampler = llama_sampler_chain_init(llama_sampler_chain_default_params());
        llama_sampler_chain_add(session->sampler, llama_sampler_init_greedy());
        session->backend = gpu
            ? std::string("LLM all layers + KQV=") + ggml_backend_dev_name(devices[0]) +
              "; encoder+adaptor weights=Metal, graph=Metal with CPU fallback for unsupported ops; encoder_threads=8"
            : "LLM+encoder+adaptor=CPU; GPU devices disabled; threads=4";
        fprintf(stderr, "[FunASR backend] %s\n", session->backend.c_str());
        return session.release();
    } catch (const std::exception & error) { last_error = error.what(); return nullptr; }
}
extern "C" const char * funasr_transcribe(void * handle, const float * samples, int count) {
    last_error.clear();
    try {
        auto & s = *static_cast<Session *>(handle);
        s.output.clear();
        if (count < WINLEN) return s.output.c_str();
        encoder_threads = s.threads;
        std::vector<float> wav(samples, samples + count);
        int T = 0; auto fbank = compute_fbank(wav, T);
        int D = 0; auto adp = run_encoder(s.encoder, fbank, T, 560, D);
        int ol=1+(T-3+2)/2; ol=1+(ol-3+2)/2; int n_aud=(ol-1)/2+1;
        const auto * vocab = llama_model_get_vocab(s.model);
        const char * prefix = "<|im_start|>system\nYou are a helpful assistant.<|im_end|>\n<|im_start|>user\n语音转写：";
        const char * suffix = "<|im_end|>\n<|im_start|>assistant\n";
        auto tokenize = [&](const char * text) {
            int n = -llama_tokenize(vocab, text, strlen(text), nullptr, 0, false, true);
            std::vector<llama_token> tokens(n);
            llama_tokenize(vocab, text, strlen(text), tokens.data(), n, false, true);
            return tokens;
        };
        auto pre = tokenize(prefix); auto suf = tokenize(suffix);
        llama_memory_clear(llama_get_memory(s.context), true);
        llama_sampler_reset(s.sampler);
        int past = 0;
        decode_batch(s.context, pre.size(), pre.data(), nullptr, 0, past, false);
        decode_batch(s.context, n_aud, nullptr, adp.data(), D, past, false);
        decode_batch(s.context, suf.size(), suf.data(), nullptr, 0, past, true);
        auto token = llama_sampler_sample(s.sampler, s.context, -1);
        for (int i = 0; i < 512; ++i) {
            if (llama_vocab_is_eog(vocab, token)) break;
            char buffer[256];
            int size = llama_token_to_piece(vocab, token, buffer, sizeof(buffer), 0, true);
            if (size > 0) s.output.append(buffer, size);
            decode_batch(s.context, 1, &token, nullptr, 0, past, true);
            token = llama_sampler_sample(s.sampler, s.context, -1);
        }
        return s.output.c_str();
    } catch (const std::exception & error) { last_error = error.what(); return nullptr; }
}
'''
destination.parent.mkdir(parents=True, exist_ok=True)
destination.write_text(core + bridge, encoding="utf-8")
