# neiro 0.7.0.8 — сборка ассемблерной реализации
# Собираем один файл ni.asm из частей и линкуем статически (без libc).

PARTS = asm/p1_head.asm asm/p2_main.asm asm/p3_parse.asm asm/p4_builtin.asm asm/p5_io.asm

# neiromantik: пути/параметры для make info/gen (переопределяются из окружения/CLI)
NANO_OUT    ?= kokan/weights/neiromantik
NANO_DATA   ?= models/neiromantik/data.txt
NANO_PROMPT ?= Привет
NANO_STEPS  ?= 80
NANO_TEMP   ?= 0.8
NANO_TOPK   ?= 16
NANO_TOPP   ?= 0.9
NANO_SEED   ?= 42
NANO_REP    ?= 0.5
NANO_WIN    ?= 8
NANO_SPLIT  ?= val
NANO_MAXW   ?= 0
EVAL_OUT    ?= kokan/eval
EVAL_T      ?= 32
MODEL_SRC   ?= kokan/weights/neiromantik-1/best
MODEL_OUT   ?= kokan/model
DIAG_MODEL  ?= kokan/weights/neiromantik-1/best
DIAG_CORPUS ?= models/neiromantik/dialog.core.txt
DIAG_LIMIT  ?= 20
DIAG_OFFSET ?= 0
LONGCTX_MODEL ?= kokan/weights/neiromantik-1/best
LONGCTX_DIST  ?= 0,4,8,16,64,256,512,1024,2048,4096,6144,8192
LONGCTX_OUT   ?= /tmp/opencode/longctx_eval.tsv
GATES_LOG     ?= kokan/autonomous.replay300/gates.txt
SWEEP_TSV     ?= kokan/autonomous.replay300/gates_sweep.tsv
LONGCTX_TSV   ?= kokan/autonomous.replay300/longctx_gate.tsv
RELEASE_VERSION ?= neiro 0.7.0.8 «autograd»
NANO_SAMPLES ?= Привет|Hello|Привет, мир|Hello world|Как дела?|The

ni: $(PARTS)
	cat $(PARTS) > asm/ni.asm
	nasm -f elf64 -o asm/ni.o asm/ni.asm
	ld -o ni asm/ni.o

hw: ni
	@sh tools/hw.sh

profile: ni
	@sh tools/profile.sh

prof: ni
	@sh tools/prof.sh

runs:
	@sh tools/runs.sh

train: ni
	@sh models/neiromantik/auto_train.sh

plan: ni
	@sh models/neiromantik/auto_train.sh --plan

ingest:
	@sh models/neiromantik/ingest.sh

pipeline: ni
	@sh models/neiromantik/pipeline.sh

pipeline-clean: ni
	@sh models/neiromantik/pipeline.sh --clean

data-clean: ni
	@./ni models/neiromantik/clean.nr models/neiromantik/data.txt kokan/data.clean.txt

corpus-stats: ni
	@./ni models/neiromantik/corpus_stats.nr $(NANO_DATA)

# математический корпус для nano (neiro-native генератор, детерминированный)
MATH_OUT    ?= kokan/math_corpus.txt
MATH_COUNT  ?= 400
mathgen: ni
	@./ni models/neiromantik/mathgen.nr $(MATH_OUT) $(MATH_COUNT)

# фиксированный held-out бенчмарк: нативный math tool в generate.nr, 15 разделов
MATH_BENCH_COUNT ?= 1500
MATH_BENCH_SEED  ?= 777013
mathbench: ni
	@./ni models/neiromantik/mathbench.nr - $(MATH_BENCH_COUNT) $(MATH_BENCH_SEED) 1

info: ni
	@./ni models/neiromantik/info.nr $(NANO_OUT)

eval: ni
	@./ni models/neiromantik/eval.nr $(NANO_OUT) $(NANO_DATA) $(NANO_SPLIT) $(NANO_MAXW)

eval-cmp: ni
	@sh tools/eval.sh --data $(NANO_DATA) --split $(NANO_SPLIT) --max $(NANO_MAXW) $(NANO_DIRS)

# замороженный eval-набор: val-хвост уже существующего корпуса (новые тексты не добавляются)
eval-freeze: ni
	@sh tools/freeze_eval.sh --data $(NANO_DATA) --out $(EVAL_OUT) --T $(EVAL_T)

eval-fixed: ni eval-freeze
	@./ni models/neiromantik/eval.nr $(NANO_OUT) $(EVAL_OUT)/eval.txt all $(NANO_MAXW)

# слить историю чекпоинтов в одну активную модель neiromantik-max
model-merge: ni
	@sh tools/merge_model.sh --version 0.7.0.8

# замороженная модель: только inference-файлы + manifest sha256 (без V*.nrw)
model-freeze: ni
	@sh tools/freeze_model.sh --src $(MODEL_SRC) --out $(MODEL_OUT) --data $(NANO_DATA)

model-verify: ni
	@sh tools/freeze_model.sh --verify --out $(MODEL_OUT)

model-check: ni
	@sh tools/freeze_model.sh --check --out $(MODEL_OUT) --data $(NANO_DATA)

# чистый релиз для внешнего пользователя: $(GIT_PROJECT)/neiro_<ver>._<ЧЧММДДММГГГГ>/
# (каталог на релиз: tar.gz + .sha256)
# (исходники+примеры+инструменты+доки+лицензия+start.md+agent+лучшая модель; без promt/бэкапов/снапшотов)
GIT_PROJECT ?= $(CURDIR)/git-project
release: ni
	@NEIRO_GIT_PROJECT=$(GIT_PROJECT) sh tools/archive.sh --release

gen: ni
	@./ni models/neiromantik/generate.nr $(NANO_OUT) "$(NANO_PROMPT)" $(NANO_STEPS) $(NANO_TEMP) $(NANO_TOPK) $(NANO_TOPP) $(NANO_SEED) $(NANO_REP) $(NANO_WIN)

samples: ni
	@sh tools/samples.sh --out $(NANO_OUT) --steps $(NANO_STEPS) --temp $(NANO_TEMP) --topk $(NANO_TOPK) --topp $(NANO_TOPP) --rep $(NANO_REP) --win $(NANO_WIN) --seed $(NANO_SEED) --prompts "$(NANO_SAMPLES)"

gpu:
	@sh tools/gpu.sh

# F4.3: прототип GPU-helper (exec) + честный замер CPU vs helper на профиле p
GM_SIZE ?= 512
GM_REPS ?= 5
gpu-matmul: ni
	@if ! command -v nvcc >/dev/null 2>&1; then echo "gpu-matmul: nvcc не найден — пропуск (F4.3 не активен)"; exit 0; fi
	@mkdir -p tochka_sborki
	@nvcc -O3 -std=c++17 -arch=native -o tochka_sborki/gpu_matmul tools/gpu_matmul.cu 2>/tmp/neiro_gm_nvcc.log || nvcc -O3 -std=c++17 -o tochka_sborki/gpu_matmul tools/gpu_matmul.cu || { echo "gpu-matmul: сборка не удалась"; cat /tmp/neiro_gm_nvcc.log; exit 2; }
	@rm -f /tmp/neiro_gm_nvcc.log
	@P=$$(sh tools/profile.sh | sed -n 's/^profile_p: cpus=\([^ ]*\) .*/\1/p'); \
	  echo "gpu-matmul: profile_p cpus=$$P NEIRO_NCPU=8 (замер внутри одного профиля)"; \
	  if [ -n "$$P" ]; then taskset -c $$P env NEIRO_NCPU=8 ./ni examples/gpu_matmul.nr $(GM_SIZE) $(GM_REPS); \
	  else NEIRO_NCPU=8 ./ni examples/gpu_matmul.nr $(GM_SIZE) $(GM_REPS); fi

# F4.3 opt-in/offline: persistent CUDA daemon (amortizes init) + NRW1 TCP client.
# Не используется в train.nr по умолчанию; для nano-размеров (M<=512) критерий
# >=1.5x end-to-end не достигнут — оставлено как эксперимент/инструмент.
gpu-daemon:
	@if ! command -v nvcc >/dev/null 2>&1; then echo "gpu-daemon: nvcc не найден — пропуск"; exit 0; fi
	@mkdir -p tochka_sborki
	@nvcc -O3 -std=c++17 -o tochka_sborki/gpu_matmul_daemon tools/gpu_matmul_daemon.cu
	@echo "gpu-daemon: built tochka_sborki/gpu_matmul_daemon (usage: ./tochka_sborki/gpu_matmul_daemon [port])"

gpu-client:
	@mkdir -p tochka_sborki
	@gcc -O2 -std=c11 -Wall -o tochka_sborki/gpu_matmul_client tools/gpu_matmul_client.c
	@echo "gpu-client: built tochka_sborki/gpu_matmul_client (usage: ./tochka_sborki/gpu_matmul_client A.nrw B.nrw C.nrw [host] [port])"

# v0.7.0.0: нативный builtin gpumatmul поверх opt-in CUDA-демона F4.3.
# Отдельная цель: default make test остаётся без GPU/демона.
test-gpu: ni gpu-daemon gpu-client
	@echo "== v0.7.0.0: gpumatmul builtin via CUDA daemon (port 19778)"
	@rm -f /tmp/neiro_gpumatmul_test.out /tmp/neiro_gpumatmul_test_daemon.log /tmp/neiro_gpumatmul_test.pid
	@(./tochka_sborki/gpu_matmul_daemon 19778 > /tmp/neiro_gpumatmul_test_daemon.log 2>&1 & echo $$! > /tmp/neiro_gpumatmul_test.pid)
	@trap 'kill $$(cat /tmp/neiro_gpumatmul_test.pid) 2>/dev/null || true; rm -f /tmp/neiro_gpumatmul_test.out /tmp/neiro_gpumatmul_test_daemon.log /tmp/neiro_gpumatmul_test.pid' EXIT INT TERM; \
	  sleep 1; \
	  NEIRO_GPU_PORT=19778 NEIRO_NCPU=2 ./ni tools/gpumatmul_test.nr > /tmp/neiro_gpumatmul_test.out 2>&1 || { rc=$$?; cat /tmp/neiro_gpumatmul_test.out; exit $$rc; }; \
	  grep -q '^GPUMATMUL OK' /tmp/neiro_gpumatmul_test.out || { cat /tmp/neiro_gpumatmul_test.out; exit 1; }

# v0.7+f32: GPU GEMM в f32 + autograd-совместимость gpumatmul (opacity daemon).
# f64-демон и старый test-gpu остаются без изменений; новый режим — f32.
gpu-daemon-f32: gpu-daemon
	@echo "gpu-daemon-f32: используйте ./tochka_sborki/gpu_matmul_daemon [port] f32"

test-gpu-f32: ni gpu-daemon gpu-client
	@echo "== v0.7+f32: gpumatmul f32 + backward (port 19779)"
	@rm -f /tmp/neiro_gpumatmul_f32_base.out /tmp/neiro_gpumatmul_f32.out /tmp/neiro_gpumatmul_f32_daemon.log /tmp/neiro_gpumatmul_f32.pid /tmp/neiro_gpu_grad.out
	@(./tochka_sborki/gpu_matmul_daemon 19779 f32 > /tmp/neiro_gpumatmul_f32_daemon.log 2>&1 & echo $$! > /tmp/neiro_gpumatmul_f32.pid)
	@trap 'kill $$(cat /tmp/neiro_gpumatmul_f32.pid) 2>/dev/null || true; rm -f /tmp/neiro_gpumatmul_f32_base.out /tmp/neiro_gpumatmul_f32.out /tmp/neiro_gpumatmul_f32_daemon.log /tmp/neiro_gpumatmul_f32.pid /tmp/neiro_gpu_grad.out' EXIT INT TERM; \
	  sleep 1; \
	  grep -q 'dtype= f32\|dtype=f32' /tmp/neiro_gpumatmul_f32_daemon.log || { cat /tmp/neiro_gpumatmul_f32_daemon.log; exit 1; }; \
	  NEIRO_GPU_PORT=19779 NEIRO_NCPU=2 ./ni tools/gpumatmul_test.nr > /tmp/neiro_gpumatmul_f32_base.out 2>&1 || { cat /tmp/neiro_gpumatmul_f32_base.out; exit 1; }; \
	  grep -q '^GPUMATMUL OK' /tmp/neiro_gpumatmul_f32_base.out || { cat /tmp/neiro_gpumatmul_f32_base.out; exit 1; }; \
	  NEIRO_GPU_PORT=19779 NEIRO_NCPU=2 ./ni tools/gpumatmul_f32_test.nr > /tmp/neiro_gpumatmul_f32.out 2>&1 || { cat /tmp/neiro_gpumatmul_f32.out; exit 1; }; \
	  grep -q '^GPUMATMUL F32 OK' /tmp/neiro_gpumatmul_f32.out || { cat /tmp/neiro_gpumatmul_f32.out; exit 1; }; \
	  NEIRO_GPU_PORT=19779 NEIRO_NCPU=2 ./ni tools/gpu_gradcheck.nr > /tmp/neiro_gpu_grad.out 2>&1 || { cat /tmp/neiro_gpu_grad.out; exit 1; }; \
	  grep -q '^GPUGRAD OK' /tmp/neiro_gpu_grad.out || { cat /tmp/neiro_gpu_grad.out; exit 1; }; \
	  cat /tmp/neiro_gpumatmul_f32_base.out; \
	  cat /tmp/neiro_gpumatmul_f32.out; \
	  cat /tmp/neiro_gpu_grad.out

# v0.7+f32: lab-обучение с NEIROMANTIK_GPU_GEMM=1 — проверка, что
# GPU-forward записывается в autograd, backward считает градиенты и best
# чекпоинт сохраняется. CPU-прогон служит эталоном (порт 19780, f32).
test-gpu-lab: ni gpu-daemon gpu-client
	@echo "== v0.7+f32: train_lab GPU GEMM + backward + save (port 19780)"
	@mkdir -p /tmp/opencode
	@rm -rf /tmp/opencode/neiro_gpu_lab_cpu /tmp/opencode/neiro_gpu_lab_f32 \
	  /tmp/opencode/neiro_gpu_lab_cpu.out /tmp/opencode/neiro_gpu_lab_f32.out \
	  /tmp/opencode/neiro_gpu_lab_daemon.log /tmp/opencode/neiro_gpu_lab.pid \
	  /tmp/opencode/neiro_gpu_lab_corpus.txt
	@python3 -c "open('/tmp/opencode/neiro_gpu_lab_corpus.txt','w').write('abcdefghij'*20+'\n')"
	@(./tochka_sborki/gpu_matmul_daemon 19780 f32 > /tmp/opencode/neiro_gpu_lab_daemon.log 2>&1 & echo $$! > /tmp/opencode/neiro_gpu_lab.pid)
	@trap 'kill $$(cat /tmp/opencode/neiro_gpu_lab.pid) 2>/dev/null || true; rm -rf /tmp/opencode/neiro_gpu_lab_cpu /tmp/opencode/neiro_gpu_lab_f32 /tmp/opencode/neiro_gpu_lab_cpu.out /tmp/opencode/neiro_gpu_lab_f32.out /tmp/opencode/neiro_gpu_lab_daemon.log /tmp/opencode/neiro_gpu_lab.pid /tmp/opencode/neiro_gpu_lab_corpus.txt' EXIT INT TERM; \
	  sleep 1; \
	  grep -q 'dtype=f32' /tmp/opencode/neiro_gpu_lab_daemon.log || { cat /tmp/opencode/neiro_gpu_lab_daemon.log; exit 1; }; \
	  env NEIRO_NCPU=2 ./ni models/neiromantik/train_lab.nr /tmp/opencode/neiro_gpu_lab_corpus.txt 1 /tmp/opencode/neiro_gpu_lab_cpu 0 8 8 8 0.01 0.9 > /tmp/opencode/neiro_gpu_lab_cpu.out 2>&1 || { cat /tmp/opencode/neiro_gpu_lab_cpu.out; exit 1; }; \
	  NEIROMANTIK_GPU_GEMM=1 NEIRO_GPU_PORT=19780 env NEIRO_NCPU=2 ./ni models/neiromantik/train_lab.nr /tmp/opencode/neiro_gpu_lab_corpus.txt 1 /tmp/opencode/neiro_gpu_lab_f32 0 8 8 8 0.01 0.9 > /tmp/opencode/neiro_gpu_lab_f32.out 2>&1 || { cat /tmp/opencode/neiro_gpu_lab_f32.out; exit 1; }; \
	  grep -q '^RESULT' /tmp/opencode/neiro_gpu_lab_f32.out || { cat /tmp/opencode/neiro_gpu_lab_f32.out; exit 1; }; \
	  test -f /tmp/opencode/neiro_gpu_lab_f32/best/We.nrw || { cat /tmp/opencode/neiro_gpu_lab_f32.out; exit 1; }; \
	  python3 -c 'import re,pathlib; f=lambda p: float(re.search(r"val_loss=\s*([0-9.]+)", pathlib.Path(p).read_text()).group(1)); a=f("/tmp/opencode/neiro_gpu_lab_cpu.out"); b=f("/tmp/opencode/neiro_gpu_lab_f32.out"); assert abs(a-b)<1e-4, (a,b); print("GPU LAB OK cpu=%.6f f32=%.6f" % (a,b))'

test: ni
	@mkdir -p kokan kokan/weights
	@echo "== version"
	@./ni version | grep -q '^neiro 0\.7\.0\.8'
	@echo "== attn smoke (inference, v0.7)"
	@./ni tools/attn_test.nr
	@echo "== attn_tiled smoke (tape op=16, v0.7.0.7)"
	@./ni tools/attn_tiled_test.nr
	@echo "== attn_causal_tiled smoke (tape op=17, v0.7.0.8)"
	@./ni tools/attn_causal_tiled_test.nr
	@echo "== gradcheck (контракт backward)"
	@./ni models/neiromantik/gradcheck.nr
	@echo "== P4 gradcheck (attn_tiled mode B vs dense; T=8192 W=512 R=0/2/4; SMT)"
	@taskset -c 1 env NEIRO_NCPU=1 ./ni tools/p4_gradcheck.nr
	@echo "== neiromantik v0.11: языки программирования (lang_solve)"
	@python3 tools/check_corpus.py models/neiromantik/langcode.core.txt kokan/weights/neiromantik-v0.11/best/vocab.txt 128 > /tmp/neiro_lang_corpus.$$.out 2>&1 || { echo "ПРОВАЛ: langcode corpus"; cat /tmp/neiro_lang_corpus.$$.out; exit 1; }
	@for spec in 'asm: что делает mov eax, 1?|Кладёт число 1 в регистр eax.' 'C: что вернёт 5 % 2?|1, остаток от деления.' 'C++: что делает push_back?|Добавляет элемент в конец vector.' 'C#: что делает await?|Ждёт результат без блокировки потока.' 'Python: результат sum([1,2,3])?|6.' 'bash: что делает $$?|Код выхода последней команды.' 'Код: что такое инвариант цикла?|Свойство, верное на каждой итерации.'; do \
	  q=$${spec%%|*}; a=$${spec#*|}; \
	  out=$$(./ni models/neiromantik/generate.nr kokan/weights/neiromantik-v0.11/best "$$q" 8 0 0 0 -1 0 8 0 1); \
	  printf '%s' "$$out" | grep -Fq "$$a" || { echo "ПРОВАЛ: lang_solve [$$q] -> $$out"; exit 1; }; \
	done
	@echo "== v0.12: сложные русские диалоги (adv_solve)"
	@python3 tools/check_corpus.py models/neiromantik/dialog_advanced.core.txt kokan/weights/neiromantik-v0.11/best/vocab.txt 128 > /tmp/neiro_adv_corpus.$$.out 2>&1 || { echo "ПРОВАЛ: dialog_advanced corpus"; cat /tmp/neiro_adv_corpus.$$.out; exit 1; }
	@for spec in 'Что значит жить хорошо?|Жить хорошо значит поступать по совести и искать смысл.' 'Что такое истина?|Истина - соответствие знания действительности, проверенное опытом.' 'Как спорить честно?|Сначала повтори позицию оппонента, потом приводи доводы.' 'Что такое предел?|Предел - значение, к которому стремится функция.'; do \
	  q=$${spec%%|*}; a=$${spec#*|}; \
	  out=$$(./ni models/neiromantik/generate.nr kokan/weights/neiromantik-v0.11/best "$$q" 8 0 0 0 -1 0 8 0 1); \
	  printf '%s' "$$out" | grep -Fq "$$a" || { echo "ПРОВАЛ: adv_solve [$$q] -> $$out"; exit 1; }; \
	done
	@echo "== единая модель neiromantik-max"
	@test -f kokan/weights/neiromantik-max/lineage.txt
	@v=$$(grep -o 'V=[0-9][0-9]*' kokan/weights/neiromantik-max/best/meta.txt | head -n1 | cut -d= -f2); \
	  ./ni models/neiromantik/info.nr kokan/weights/neiromantik-max/best | grep -q "^vocab V: $$v$$" || { echo "ПРОВАЛ: vocab info != meta (V=$$v)"; exit 1; }
	@echo "== v0.6.5: argmaxrow + NEIROMANTIK_PROF"
	@printf '%s\n' \
	  'print argc()' \
	  'print arg(0)' \
	  'print arg(9)' \
	  'if streq(env("NEIRO_TEST_K"), "v42") != 1' \
	  '    print "ASSERT FAIL: env"' \
	  '    let m = zeros(1, 1)' \
	  '    print at(m, 1, 1)' \
	  'end' \
	  'if abs(pow(2,10) - 1024) > 0.000001' \
	  '    print "ASSERT FAIL: pow"' \
	  '    let m = zeros(1, 1)' \
	  '    print at(m, 1, 1)' \
	  'end' \
	  'if round(2.6) != 3' \
	  '    print "ASSERT FAIL: round"' \
	  '    let m = zeros(1, 1)' \
	  '    print at(m, 1, 1)' \
	  'end' \
	  'print "sys ok"' \
	  > /tmp/neiro_sys.$$.nr; \
	  NEIRO_TEST_K=v42 ./ni /tmp/neiro_sys.$$.nr hello > /tmp/neiro_sys.$$.out || { echo "ПРОВАЛ: sys"; cat /tmp/neiro_sys.$$.out; rm -f /tmp/neiro_sys.$$.nr /tmp/neiro_sys.$$.out; exit 1; }; \
	  grep -q '^1$$' /tmp/neiro_sys.$$.out && grep -q '^hello$$' /tmp/neiro_sys.$$.out && grep -q '^sys ok$$' /tmp/neiro_sys.$$.out || { echo "ПРОВАЛ: sys out"; cat /tmp/neiro_sys.$$.out; rm -f /tmp/neiro_sys.$$.nr /tmp/neiro_sys.$$.out; exit 1; }; \
	  rm -f /tmp/neiro_sys.$$.nr /tmp/neiro_sys.$$.out

	@echo "== v0.7.0.0: tiled attention / matcap"
	@NEIRO_NCPU=2 ./ni tools/attn_test.nr > /tmp/neiro_attn.$$.out 2>&1 || { echo "ПРОВАЛ: attn"; cat /tmp/neiro_attn.$$.out; rm -f /tmp/neiro_attn.$$.out; exit 1; }
	@grep -q '^ATTN OK$$' /tmp/neiro_attn.$$.out || { echo "ПРОВАЛ: attn (нет OK)"; cat /tmp/neiro_attn.$$.out; rm -f /tmp/neiro_attn.$$.out; exit 1; }
	@rm -f /tmp/neiro_attn.$$.out

	@echo "== v0.7.0.5: KV-cache == generate_v2 (по ответам на промпты)"
	@python3 -m py_compile tools/gen_arch_kv.py tools/test_kv_gen.py \
	  || { echo "ПРОВАЛ: kv gen compile"; exit 1; }
	@python3 tools/test_kv_gen.py > /tmp/neiro_kv_gen.$$.out 2>&1 \
	  || { cat /tmp/neiro_kv_gen.$$.out; rm -f /tmp/neiro_kv_gen.$$.out; exit 1; }
	@grep -q '^KV GEN OK$$' /tmp/neiro_kv_gen.$$.out \
	  || { cat /tmp/neiro_kv_gen.$$.out; rm -f /tmp/neiro_kv_gen.$$.out; exit 1; }
	@rm -f /tmp/neiro_kv_gen.$$.out

	@echo "== v0.6.3: математика/nn"
	@printf '%s\n' \
	  'func assert(ok, name)' \
	  '    if ok == 0' \
	  '        print "ASSERT FAIL:", name' \
	  '        let m = zeros(1, 1)' \
	  '        print at(m, 1, 1)' \
	  '    end' \
	  'end' \
	  'func anear(a, b, eps, name)' \
	  '    let d = abs(a - b)' \
	  '    if d > eps' \
	  '        print "ASSERT FAIL:", name, a, b' \
	  '        let m = zeros(1, 1)' \
	  '        print at(m, 1, 1)' \
	  '    end' \
	  'end' \
	  'assert(abs(-3) == 3, "abs")' \
	  'anear(sqrt(9), 3, 0.000000001, "sqrt")' \
	  'anear(log(1), 0, 0.000000001, "log1")' \
	  'anear(exp(log(2)), 2, 0.000001, "explog")' \
	  'assert(floor(3.7) == 3, "floor")' \
	  'assert(floor(-1.2) == -2, "floor neg")' \
	  'assert(ceil(3.2) == 4, "ceil")' \
	  'assert(min(5, 2) == 2, "min")' \
	  'assert(max(5, 2) == 5, "max")' \
	  'assert(gcd(12, 8) == 4, "gcd")' \
	  'assert(gcd(-24, 18) == 6, "gcd neg")' \
	  'assert(gcd(7, 0) == 7, "gcd zero")' \
	  'assert(gcd(0, 0) == 0, "gcd 00")' \
	  'anear(relu(-2), 0, 0.000000001, "relu s")' \
	  'anear(relu(3), 3, 0.000000001, "relu s2")' \
	  'anear(sigmoid(0), 0.5, 0.000000001, "sig0")' \
	  'let r = relu(mat(1,3, -1, 0, 2))' \
	  'anear(at(r,0,0), 0, 0.000000001, "relu m0")' \
	  'anear(at(r,0,2), 2, 0.000000001, "relu m2")' \
	  'let sg = sigmoid(mat(1,1, 0))' \
	  'anear(at(sg,0,0), 0.5, 0.000000001, "sig m")' \
	  'let am = mat(2,3, 1,9,3, 4,5,6)' \
	  'assert(argmax(am) == 1, "argmax")' \
	  'assert(argmaxrow(am, 0) == 1, "argmaxrow 0")' \
	  'assert(argmaxrow(am, 1) == 2, "argmaxrow 1")' \
	  'anear(pow(2, 8), 256, 0.000001, "pow")' \
	  'let pi = 0' \
	  'while pi < 16' \
	  '    anear(pow(7, 3), 343, 0.000001, "pow repeat")' \
	  '    let pi = pi + 1' \
	  'end' \
	  'print "math nn ok"' \
	  > /tmp/neiro_math.$$.nr; \
	  ./ni /tmp/neiro_math.$$.nr > /tmp/neiro_math.$$.out || { echo "ПРОВАЛ: math/nn"; cat /tmp/neiro_math.$$.out; rm -f /tmp/neiro_math.$$.nr /tmp/neiro_math.$$.out; exit 1; }; \
	  grep -q '^math nn ok$$' /tmp/neiro_math.$$.out || { echo "ПРОВАЛ: нет math nn ok"; cat /tmp/neiro_math.$$.out; rm -f /tmp/neiro_math.$$.nr /tmp/neiro_math.$$.out; exit 1; }; \
	  rm -f /tmp/neiro_math.$$.nr /tmp/neiro_math.$$.out

	@echo "== codepoints: O(n) UTF-8 -> кодовая точка (1 проход)"
	@printf '%s\n' \
	  'func assert(ok, name)' \
	  '    if ok == 0' \
	  '        print "ASSERT FAIL:", name' \
	  '        let m = zeros(1, 1)' \
	  '        print at(m, 1, 1)' \
	  '    end' \
	  'end' \
	  'let m = codepoints("Привет")' \
	  'assert(rows(m) == 6, "cp rows")' \
	  'assert(cols(m) == 1, "cp cols")' \
	  'assert(at(m,0,0) == 1055, "cp cyr P")' \
	  'assert(at(m,5,0) == 1090, "cp cyr t")' \
	  'assert(rows(codepoints("")) == 0, "cp empty")' \
	  'let em = codepoints("AБ😀")' \
	  'assert(rows(em) == 3, "cp emoji len")' \
	  'assert(at(em,2,0) == 128512, "cp emoji cp")' \
	  'print "codepoints ok"' \
	  > /tmp/neiro_cp.$$.nr; \
	  ./ni /tmp/neiro_cp.$$.nr > /tmp/neiro_cp.$$.out || { echo "ПРОВАЛ: codepoints"; cat /tmp/neiro_cp.$$.out; rm -f /tmp/neiro_cp.$$.nr /tmp/neiro_cp.$$.out; exit 1; }; \
	  grep -q '^codepoints ok$$' /tmp/neiro_cp.$$.out || { echo "ПРОВАЛ: нет codepoints ok"; cat /tmp/neiro_cp.$$.out; rm -f /tmp/neiro_cp.$$.nr /tmp/neiro_cp.$$.out; exit 1; }; \
	  rm -f /tmp/neiro_cp.$$.nr /tmp/neiro_cp.$$.out

	@echo "== v0.6/G6.0: текстовые примитивы (постоянные)"
	@printf '%s\n' \
	  'func assert(ok, name)' \
	  '    if ok == 0' \
	  '        print "ASSERT FAIL:", name' \
	  '        let m = zeros(1, 1)' \
	  '        print at(m, 1, 1)' \
	  '    end' \
	  'end' \
	  'assert(streq(tostr(12.5), "12.500000"), "tostr")' \
	  'assert(streq(tostr(-0.25), "-0.250000"), "tostr negative")' \
	  'assert(streq(itos(42), "42"), "itos")' \
	  'assert(streq(itos(-7), "-7"), "itos negative")' \
	  'assert(blen(chr(10)) == 1, "chr length")' \
	  'assert(bchr(chr(10), 0) == 10, "chr byte")' \
	  'assert(blen(chr(1087)) == 2, "chr utf8 len")' \
	  'assert(schr(chr(1087), 0) == 1087, "chr utf8 roundtrip")' \
	  'assert(streq(strcat(chr(1087), chr(1088)), "пр"), "chr cyr")' \
	  'assert(blen(chr(128512)) == 4, "chr emoji len")' \
	  'assert(schr(chr(128512), 0) == 128512, "chr emoji cp")' \
	  'assert(slen(chr(-1)) == 0, "chr invalid")' \
	  'assert(slen(chr(1114112)) == 0, "chr too big")' \
	  'assert(slen(chr(55296)) == 0, "chr surrogate")' \
	  'let p = "kokan/weights/_g60.txt"' \
	  'write_text(p, "ab")' \
	  'append_text(p, "cd")' \
	  'assert(streq(read_text(p), "abcd"), "text roundtrip")' \
	  'assert(tonum("-12.5e2") == -1250, "tonum")' \
	  'assert(tonum("abc") == 0, "tonum bad")' \
	  'assert(streq(itos(-12), "-12"), "itos -12")' \
	  'let nl = chr(10)' \
	  'assert(blen(nl) == 1, "chr nl len")' \
	  'assert(bchr(nl, 0) == 10, "chr nl byte")' \
	  'assert(slen(version()) > 0, "version")' \
	  'let lg = lang()' \
	  'assert(streq(lg, "ru") + streq(lg, "en") == 1, "lang")' \
	  'print "text primitives ok"' \
	  > /tmp/neiro_fmt.$$.nr; \
	  ./ni /tmp/neiro_fmt.$$.nr > /tmp/neiro_fmt.$$.out || { echo "ПРОВАЛ: текстовые примитивы"; cat /tmp/neiro_fmt.$$.out; rm -f /tmp/neiro_fmt.$$.nr /tmp/neiro_fmt.$$.out; exit 1; }; \
	  grep -q '^text primitives ok$$' /tmp/neiro_fmt.$$.out || { echo "ПРОВАЛ: нет text primitives ok"; cat /tmp/neiro_fmt.$$.out; rm -f /tmp/neiro_fmt.$$.nr /tmp/neiro_fmt.$$.out; exit 1; }; \
	  rm -f /tmp/neiro_fmt.$$.nr /tmp/neiro_fmt.$$.out
	@echo "== G6.0: envp в exec/naz_run"
	@printf '%s\n' 'print lang()' > /tmp/neiro_langchild.$$.nr; \
	  printf '%s\n' 'func assert(ok, name)' '    if ok == 0' '        print "ASSERT FAIL:", name' '        let m = zeros(1, 1)' '        print at(m, 1, 1)' '    end' 'end' 'let c = read_text("/tmp/neiro_langchild.$$.nr")' 'let n = neiro(c)' 'let r = naz_run(n)' 'assert(r == 0, "naz_run rc")' 'print "naz env ok"' > /tmp/neiro_nazenv.$$.nr; \
	  NEIRO_LANG=en ./ni /tmp/neiro_nazenv.$$.nr > /tmp/neiro_nazenv.$$.out || { echo "ПРОВАЛ: naz_run env"; cat /tmp/neiro_nazenv.$$.out; rm -f /tmp/neiro_langchild.$$.nr /tmp/neiro_nazenv.$$.nr /tmp/neiro_nazenv.$$.out; exit 1; }; \
	  grep -q '^naz env ok$$' /tmp/neiro_nazenv.$$.out || { echo "ПРОВАЛ: нет naz env ok"; cat /tmp/neiro_nazenv.$$.out; rm -f /tmp/neiro_langchild.$$.nr /tmp/neiro_nazenv.$$.nr /tmp/neiro_nazenv.$$.out; exit 1; }; \
	  printf '%s\n' 'func assert(ok, name)' '    if ok == 0' '        print "ASSERT FAIL:", name' '        let m = zeros(1, 1)' '        print at(m, 1, 1)' '    end' 'end' 'let r = exec("printenv NEIRO_LANG > /tmp/neiro_execenv.$$.out")' 'assert(r == 0, "exec rc")' 'let v = read_text("/tmp/neiro_execenv.$$.out")' 'assert(strfind(v, "en") >= 0, "exec env value")' 'print "exec env ok"' > /tmp/neiro_execenv.$$.nr; \
	  NEIRO_LANG=en ./ni /tmp/neiro_execenv.$$.nr > /tmp/neiro_execenv.$$.out2 || { echo "ПРОВАЛ: exec env"; cat /tmp/neiro_execenv.$$.out2 /tmp/neiro_execenv.$$.out 2>/dev/null || true; rm -f /tmp/neiro_langchild.$$.nr /tmp/neiro_nazenv.$$.nr /tmp/neiro_nazenv.$$.out /tmp/neiro_execenv.$$.nr /tmp/neiro_execenv.$$.out /tmp/neiro_execenv.$$.out2; exit 1; }; \
	  grep -q '^exec env ok$$' /tmp/neiro_execenv.$$.out2 || { echo "ПРОВАЛ: нет exec env ok"; cat /tmp/neiro_execenv.$$.out2 /tmp/neiro_execenv.$$.out 2>/dev/null || true; rm -f /tmp/neiro_langchild.$$.nr /tmp/neiro_nazenv.$$.nr /tmp/neiro_nazenv.$$.out /tmp/neiro_execenv.$$.nr /tmp/neiro_execenv.$$.out /tmp/neiro_execenv.$$.out2; exit 1; }; \
	  rm -f /tmp/neiro_langchild.$$.nr /tmp/neiro_nazenv.$$.nr /tmp/neiro_nazenv.$$.out /tmp/neiro_execenv.$$.nr /tmp/neiro_execenv.$$.out /tmp/neiro_execenv.$$.out2
	@echo "== hw: отчёт о железе (модель, ядра, P/E, память, профили)"
	@sh tools/hw.sh > /tmp/neiro_hw.$$.out
	@grep -q '^model: ' /tmp/neiro_hw.$$.out
	@grep -q '^cores: [0-9]' /tmp/neiro_hw.$$.out
	@grep -q '^threads: [0-9]' /tmp/neiro_hw.$$.out
	@grep -q '^memory: ' /tmp/neiro_hw.$$.out
	@grep -q '^ni_ncpu: [0-9]' /tmp/neiro_hw.$$.out
	@grep -q '^profiles: p=[0-9]* physical=[0-9]* logical=[0-9]*$$' /tmp/neiro_hw.$$.out
	@grep -q '^gpu: ' /tmp/neiro_hw.$$.out
	@grep -q '^gpu_mem_mib: [0-9]' /tmp/neiro_hw.$$.out
	@rm -f /tmp/neiro_hw.$$.out
	@echo "== profile: советник по профилям и ёмкости"
	@sh tools/profile.sh > /tmp/neiro_prof.$$.out
	@grep -q '^profile_p: cpus=' /tmp/neiro_prof.$$.out
	@grep -q '^profile_physical: cpus=' /tmp/neiro_prof.$$.out
	@grep -q '^profile_logical: cpus=' /tmp/neiro_prof.$$.out
	@grep -q '^nano_safe: D=' /tmp/neiro_prof.$$.out
	@grep -q '^gpu_path: ' /tmp/neiro_prof.$$.out
	@rm -f /tmp/neiro_prof.$$.out
	@echo "== ресурсы: cpuinfo()/ncpu()"
	@./ni examples/cpu.nr > /tmp/neiro_cpu.$$.out
	@grep -q '^cpuinfo: affinity=' /tmp/neiro_cpu.$$.out
	@grep -q '^ncpu: ' /tmp/neiro_cpu.$$.out
	@A=$$(sed -n 's/.*affinity=\([0-9]*\).*/\1/p' /tmp/neiro_cpu.$$.out); \
	 N=$$(sed -n 's/.*effective=\([0-9]*\).*/\1/p' /tmp/neiro_cpu.$$.out); \
	 E=$$(sed -n 's/^ncpu: \([0-9]*\)$$/\1/p' /tmp/neiro_cpu.$$.out); \
	 test -n "$$A" -a -n "$$N" -a -n "$$E" || { echo "ПРОВАЛ: не разобрать cpuinfo/ncpu"; cat /tmp/neiro_cpu.$$.out; exit 1; }; \
	 test "$$N" -ge 1 || { echo "ПРОВАЛ: effective < 1"; exit 1; }; \
	 test "$$N" -le "$$A" || { echo "ПРОВАЛ: effective > affinity"; exit 1; }; \
	 test "$$E" -eq "$$N" || { echo "ПРОВАЛ: ncpu() != effective"; exit 1; }; \
	 rm -f /tmp/neiro_cpu.$$.out
	@echo "== негатив: taskset ограничивает ncpu()"
	@FC=$$(grep Cpus_allowed_list /proc/self/status | sed 's/.*:[[:space:]]*//' | cut -d, -f1 | cut -d- -f1); \
	 if command -v taskset >/dev/null 2>&1 && [ -n "$$FC" ]; then \
	   taskset -c "$$FC" ./ni examples/cpu.nr > /tmp/neiro_cpu1.$$.out || { echo "ПРОВАЛ: taskset запуск"; cat /tmp/neiro_cpu1.$$.out; rm -f /tmp/neiro_cpu1.$$.out; exit 1; }; \
	   grep -q '^ncpu: 1$$' /tmp/neiro_cpu1.$$.out || { echo "ПРОВАЛ: под taskset ncpu() != 1"; cat /tmp/neiro_cpu1.$$.out; rm -f /tmp/neiro_cpu1.$$.out; exit 1; }; \
	   rm -f /tmp/neiro_cpu1.$$.out; \
	 else echo "🟡 taskset недоступен — негативная проверка ncpu() не выполнена"; fi
	@echo "== NEIRO_NCPU ограничивает ncpu()"
	@NEIRO_NCPU=1 ./ni examples/cpu.nr > /tmp/neiro_ncpu1.$$.out; \
	 grep -q '^ncpu: 1$$' /tmp/neiro_ncpu1.$$.out || { echo "ПРОВАЛ: NEIRO_NCPU=1 не ограничил ncpu()"; cat /tmp/neiro_ncpu1.$$.out; rm -f /tmp/neiro_ncpu1.$$.out; exit 1; }; \
	 grep -q ' effective=1 ' /tmp/neiro_ncpu1.$$.out || { echo "ПРОВАЛ: NEIRO_NCPU=1 не отразился в cpuinfo()"; cat /tmp/neiro_ncpu1.$$.out; rm -f /tmp/neiro_ncpu1.$$.out; exit 1; }; \
	 rm -f /tmp/neiro_ncpu1.$$.out
	@echo "== matmul_parallel: N=1 vs N=2 и N=effective (побитово, M=97..1023)"
	@T1=$$(mktemp -d); T2=$$(mktemp -d); T3=$$(mktemp -d); \
	 E=$$(./ni examples/cpu.nr | sed -n 's/.*effective=\([0-9]*\).*/\1/p' | head -1); \
	 NEIRO_NCPU=1 ./ni examples/matmul_parallel.nr "$$T1/" > /tmp/neiro_mp1.$$.out || { echo "ПРОВАЛ: matmul N=1"; cat /tmp/neiro_mp1.$$.out; rm -rf "$$T1" "$$T2" "$$T3" /tmp/neiro_mp1.$$.out; exit 1; }; \
	 NEIRO_NCPU=2 ./ni examples/matmul_parallel.nr "$$T2/" > /tmp/neiro_mp2.$$.out || { echo "ПРОВАЛ: matmul N=2"; cat /tmp/neiro_mp2.$$.out; rm -rf "$$T1" "$$T2" "$$T3" /tmp/neiro_mp2.$$.out; exit 1; }; \
	 for M in 97 128 255 512 1023; do \
	   cmp "$$T1/mp_$$M.nrw" "$$T2/mp_$$M.nrw" || { echo "ПРОВАЛ: M=$$M N=1 != N=2"; rm -rf "$$T1" "$$T2" "$$T3" /tmp/neiro_mp1.$$.out /tmp/neiro_mp2.$$.out; exit 1; }; \
	 done; \
	 if [ -n "$$E" ] && [ "$$E" -gt 2 ]; then \
	   NEIRO_NCPU=$$E ./ni examples/matmul_parallel.nr "$$T3/" > /tmp/neiro_mpE.$$.out || { echo "ПРОВАЛ: matmul N=$$E"; cat /tmp/neiro_mpE.$$.out; rm -rf "$$T1" "$$T2" "$$T3" /tmp/neiro_mp1.$$.out /tmp/neiro_mp2.$$.out /tmp/neiro_mpE.$$.out; exit 1; }; \
	   for M in 97 128 255 512 1023; do \
	     cmp "$$T1/mp_$$M.nrw" "$$T3/mp_$$M.nrw" || { echo "ПРОВАЛ: M=$$M N=1 != N=$$E"; rm -rf "$$T1" "$$T2" "$$T3" /tmp/neiro_mp1.$$.out /tmp/neiro_mp2.$$.out /tmp/neiro_mpE.$$.out; exit 1; }; \
	   done; \
	 else echo "🟡 effective=$$E <= 2 — сравнение с N=E пропущено"; fi; \
	 rm -rf "$$T1" "$$T2" "$$T3" /tmp/neiro_mp1.$$.out /tmp/neiro_mp2.$$.out /tmp/neiro_mpE.$$.out
	@echo "== примеры с assert"
	@NEIRO_OLLAMA=http://127.0.0.1:1 ./ni examples/emanations.nr > /tmp/neiro_emanations.$$.out
	@grep -q 'код завершения emanations:' /tmp/neiro_emanations.$$.out && rm -f /tmp/neiro_emanations.$$.out
	@./ni examples/hello.nr
	@./ni examples/functions.nr
	@./ni examples/azbuka.nr
	@./ni examples/weights.nr
	@./ni examples/weights_registry.nr
	@./ni examples/xor.nr
	@./ni examples/state.nr
	@./ni examples/naz_run.nr
	@./ni examples/gc.nr
	@./ni examples/autograd.nr
	@./ni examples/classify.nr
	@./ni examples/transformer.nr
	@./ni examples/train.nr > /tmp/neiro_train.$$.out
	@grep -q '^METRIC=' /tmp/neiro_train.$$.out && rm -f /tmp/neiro_train.$$.out
	@./ni examples/net.nr > /tmp/neiro_net.$$.out
	@grep -q 'tcp_connect fd =' /tmp/neiro_net.$$.out && rm -f /tmp/neiro_net.$$.out
	@echo "== http_post: ответ содержит ожидаемую подстроку (neiro-native сервер)"
	@timeout 10 ./ni examples/http_srv.nr 18081 NEIRO_HTTP_OK & SRV=$$!; \
	  sleep 0.3; \
	  printf '%s\n' \
	    'func assert(ok, name)' \
	    '    if ok == 0' \
	    '        print "ASSERT FAIL:", name' \
	    '        let abort_m = zeros(1, 1)' \
	    '        print at(abort_m, 1, 1)' \
	    '    end' \
	    'end' \
	    'let dup = tcp_listen(18081)' \
	    'assert(dup == -1, "tcp_listen: занятый порт должен вернуть -1")' \
	    'let a = http_post("127.0.0.1", 18081, "/probe", "payload")' \
	    'print "http_post:", a' \
	    'assert(strfind(a, "NEIRO_HTTP_OK") >= 0, "http_post: expected body substring")' \
	    'assert(slen(a) > 0, "http_post: non-empty response")' \
	    > /tmp/neiro_http_probe.$$.nr; \
	  timeout 10 ./ni /tmp/neiro_http_probe.$$.nr > /tmp/neiro_http_probe.$$.out 2>&1; RC=$$?; \
	  kill $$SRV 2>/dev/null; wait $$SRV 2>/dev/null; \
	  if [ $$RC -ne 0 ] || ! grep -q 'NEIRO_HTTP_OK' /tmp/neiro_http_probe.$$.out; then \
	    echo "ПРОВАЛ: http_post не вернул ожидаемую подстроку"; \
	    cat /tmp/neiro_http_probe.$$.out; \
	    rm -f /tmp/neiro_http_probe.$$.nr /tmp/neiro_http_probe.$$.out; \
	    exit 1; \
	  fi; \
	  rm -f /tmp/neiro_http_probe.$$.nr /tmp/neiro_http_probe.$$.out
	@echo "== json_escape/json_get: roundtrip, unicode, суррогаты, негативы"
	@./ni examples/json.nr > /tmp/neiro_json.$$.out 2>&1 || { echo "ПРОВАЛ: json"; cat /tmp/neiro_json.$$.out; rm -f /tmp/neiro_json.$$.out; exit 1; }
	@grep -q '^JSON OK' /tmp/neiro_json.$$.out || { echo "ПРОВАЛ: json нет JSON OK"; cat /tmp/neiro_json.$$.out; rm -f /tmp/neiro_json.$$.out; exit 1; }
	@rm -f /tmp/neiro_json.$$.out
	@echo "== мост Ollama на neiro: llm_patch.nr/emanations.nr против neiro-сервера"
	@rm -rf /tmp/neiro_llm_bridge; mkdir -p /tmp/neiro_llm_bridge
	@BODY='{"response": "```diff\n--- a/f\n+++ b/f\n@@ -1 +1 @@\n-old\n+new\n```"}'; \
	  timeout 15 ./ni examples/http_srv.nr 18092 "$$BODY" & SRV=$$!; \
	  sleep 0.3; \
	  NEIRO_OLLAMA=http://127.0.0.1:18092 ./ni tools/llm_patch.nr "тест" /tmp/neiro_llm_bridge > /tmp/neiro_llm_bridge/out.txt 2>&1; RC=$$?; \
	  wait $$SRV 2>/dev/null; \
	  if [ $$RC -ne 0 ]; then echo "ПРОВАЛ: llm_patch.nr мост (rc=$$RC)"; cat /tmp/neiro_llm_bridge/out.txt; exit 1; fi; \
	  grep -q -- '--- a/f' /tmp/neiro_llm_bridge/proposal.patch || { echo "ПРОВАЛ: патч не извлечён"; cat /tmp/neiro_llm_bridge/llm_raw.txt; exit 1; }; \
	  grep -q '+new' /tmp/neiro_llm_bridge/proposal.patch || { echo "ПРОВАЛ: тело патча"; cat /tmp/neiro_llm_bridge/proposal.patch; exit 1; }
	@BODY='{"response": "let x = 1"}'; \
	  timeout 15 ./ni examples/http_srv.nr 18093 "$$BODY" & SRV=$$!; \
	  sleep 0.3; \
	  NEIRO_OLLAMA=http://127.0.0.1:18093 ./ni tools/emanations.nr "тест" > /tmp/neiro_llm_bridge/em.txt 2>&1; RC=$$?; \
	  wait $$SRV 2>/dev/null; \
	  if [ $$RC -ne 0 ]; then echo "ПРОВАЛ: emanations.nr мост (rc=$$RC)"; cat /tmp/neiro_llm_bridge/em.txt; exit 1; fi; \
	  grep -q 'let x = 1' /tmp/neiro_llm_bridge/em.txt || { echo "ПРОВАЛ: ответ emanations"; cat /tmp/neiro_llm_bridge/em.txt; exit 1; }
	@NEIRO_OLLAMA=http://127.0.0.1:1 ./ni tools/llm_patch.nr "тест" /tmp/neiro_llm_bridge > /tmp/neiro_llm_bridge/down.txt 2>&1; RC=$$?; \
	  if [ $$RC -ne 2 ]; then echo "ПРОВАЛ: llm_patch.nr без Ollama должен rc=2 (got $$RC)"; cat /tmp/neiro_llm_bridge/down.txt; exit 1; fi
	@rm -rf /tmp/neiro_llm_bridge
	@echo "== neiro_serve: своя LLM через Ollama API (tags/version/current/models/select/generate/chat, кириллица)"
	@NEIROMANTIK_MODEL_DIR=$(MODEL_SRC) NEIRO_OLLAMA_PORT=18114 timeout 90 ./ni tools/neiro_serve.nr > /tmp/neiro_serve_srv.$$.log 2>&1 & SRV=$$!; \
	  sleep 0.5; \
	  timeout 60 ./ni tools/neiro_probe.nr 18114 > /tmp/neiro_probe.$$.out 2>&1; RC=$$?; \
	  kill $$SRV 2>/dev/null; wait $$SRV 2>/dev/null; \
	  if [ $$RC -ne 0 ] || ! grep -q '^NEIRO API OK$$' /tmp/neiro_probe.$$.out; then \
	    echo "ПРОВАЛ: neiro_serve API (rc=$$RC)"; \
	    cat /tmp/neiro_probe.$$.out; cat /tmp/neiro_serve_srv.$$.log; \
	    rm -f /tmp/neiro_probe.$$.out /tmp/neiro_serve_srv.$$.log; exit 1; \
	  fi; \
	  rm -f /tmp/neiro_probe.$$.out /tmp/neiro_serve_srv.$$.log
	@echo "== веб-чат: индикация текущей модели и смена модели"
	@for s in '/api/current' 'modelinfo' 'modelSelect' 'switchModelBtn' '/api/select'; do \
	  grep -q "$$s" tools/neiro_chat.html || { echo "ПРОВАЛ: в чате нет $$s"; exit 1; }; \
	done
	@echo "== save/load: матрица > 1 МiB (регрессия усечения FILEBUFSZ) + битый файл"
	@printf '%s\n' \
	  'func assert(ok, name)' \
	  '    if ok == 0' \
	  '        print "ASSERT FAIL:", name' \
	  '        let abort_m = zeros(1, 1)' \
	  '        print at(abort_m, 1, 1)' \
	  '    end' \
	  'end' \
	  'let M = 512' \
	  'let A = scalem(ones(M, M), 0.5)' \
	  'setat(A, 0, 0, 7)' \
	  'setat(A, 511, 511, 9)' \
	  'setat(A, 255, 509, 11)' \
	  'save(A, "/tmp/neiro_bigload.nrw")' \
	  'let B = load("/tmp/neiro_bigload.nrw")' \
	  'assert(at(B, 0, 0) == 7, "big load [0,0]")' \
	  'assert(at(B, 511, 511) == 9, "big load [511,511]")' \
	  'assert(at(B, 255, 509) == 11, "big load [255,509] за 1 МiB")' \
	  'let s = at(sum(sum(B, 0), 1), 0, 0)' \
	  'assert(s == 131097.5, "big load sum")' \
	  'print "BIGLOAD OK"' \
	  > /tmp/neiro_bigload.$$.nr; \
	  ./ni /tmp/neiro_bigload.$$.nr > /tmp/neiro_bigload.$$.out 2>&1; RC=$$?; \
	  if [ $$RC -ne 0 ] || ! grep -q 'BIGLOAD OK' /tmp/neiro_bigload.$$.out; then echo "ПРОВАЛ: save/load > 1 МiB"; cat /tmp/neiro_bigload.$$.out; rm -f /tmp/neiro_bigload.$$.nr /tmp/neiro_bigload.$$.out; exit 1; fi; \
	  cp /tmp/neiro_bigload.nrw /tmp/neiro_trunc.nrw; truncate -s 100 /tmp/neiro_trunc.nrw; \
	  printf 'let B = load("/tmp/neiro_trunc.nrw")\nprint "UNREACHABLE"\n' > /tmp/neiro_trunc.$$.nr; \
	  timeout 10 ./ni /tmp/neiro_trunc.$$.nr > /tmp/neiro_trunc.$$.out 2>&1; RC=$$?; \
	  if [ $$RC -eq 0 ] || [ $$RC -ge 128 ] || ! grep -q 'неверный формат' /tmp/neiro_trunc.$$.out; then echo "ПРОВАЛ: усечённый NRW1 должен давать чистую ошибку (rc=$$RC)"; cat /tmp/neiro_trunc.$$.out; rm -f /tmp/neiro_bigload.$$.nr /tmp/neiro_bigload.$$.out /tmp/neiro_trunc.$$.nr /tmp/neiro_trunc.$$.out /tmp/neiro_bigload.nrw /tmp/neiro_trunc.nrw; exit 1; fi; \
	  rm -f /tmp/neiro_bigload.$$.nr /tmp/neiro_bigload.$$.out /tmp/neiro_trunc.$$.nr /tmp/neiro_trunc.$$.out /tmp/neiro_bigload.nrw /tmp/neiro_trunc.nrw
	@echo "== bench: ресурсы, M/N/N_used, gflops [min..max], eff, пул"
	@./ni bench > /tmp/neiro_bench.$$.out
	@grep -q '^cpuinfo: affinity=' /tmp/neiro_bench.$$.out
	@grep -q '^ncpu: ' /tmp/neiro_bench.$$.out
	@grep -Eq '^M=64 N=1 N_used=[0-9]+ gflops=[0-9.]+ \[[0-9.]+\.\.[0-9.]+\] pool=[0-9]+/[0-9]+$$' /tmp/neiro_bench.$$.out
	@grep -Eq '^M=512 N=1 N_used=1 gflops=[0-9.]+ \[[0-9.]+\.\.[0-9.]+\] pool=[0-9]+/[0-9]+$$' /tmp/neiro_bench.$$.out
	@E=$$(sed -n 's/.*effective=\([0-9]*\).*/\1/p' /tmp/neiro_bench.$$.out | head -1); \
	 test -n "$$E" || { echo "ПРОВАЛ: нет effective в bench"; cat /tmp/neiro_bench.$$.out; rm -f /tmp/neiro_bench.$$.out; exit 1; }; \
	 if [ "$$E" -ge 2 ]; then \
	   grep -Eq '^M=512 N=2 N_used=[0-9]+ gflops=[0-9.]+ \[[0-9.]+\.\.[0-9.]+\] eff=[0-9]+\.[0-9][0-9] pool=[0-9]+/[0-9]+$$' /tmp/neiro_bench.$$.out || { echo "ПРОВАЛ: нет N_used/eff= в M=512 N=2"; cat /tmp/neiro_bench.$$.out; rm -f /tmp/neiro_bench.$$.out; exit 1; }; \
	   grep -Eq "^M=512 N=$$E N_used=[0-9]+ gflops=[0-9.]+ \\[[0-9.]+\\.\\.[0-9.]+\\] eff=[0-9]+\\.[0-9][0-9] pool=[0-9]+/[0-9]+$$" /tmp/neiro_bench.$$.out || { echo "ПРОВАЛ: нет строки N=effective с N_used/eff="; cat /tmp/neiro_bench.$$.out; rm -f /tmp/neiro_bench.$$.out; exit 1; }; \
	   if grep -Eq '^M=64 .*eff=' /tmp/neiro_bench.$$.out; then echo "ПРОВАЛ: eff= печатается при M<96"; cat /tmp/neiro_bench.$$.out; rm -f /tmp/neiro_bench.$$.out; exit 1; fi; \
	 fi; \
	 rm -f /tmp/neiro_bench.$$.out
	@echo "== негативные проверки: assert и маркер NAZ"
	@printf 'func assert(ok, name)\n    if ok == 0\n        print "ASSERT FAIL:", name\n        let m = zeros(1, 1)\n        print at(m, 1, 1)\n    end\nend\nassert(1 == 0, "negative")\n' > /tmp/neiro_neg_assert.$$.nr; \
	  if ./ni /tmp/neiro_neg_assert.$$.nr >/dev/null 2>&1; then \
	    echo "ПРОВАЛ: assert не прервал программу"; rm -f /tmp/neiro_neg_assert.$$.nr; exit 1; \
	  fi; rm -f /tmp/neiro_neg_assert.$$.nr
	@printf 'print разнейро("ndn4n8nhne")\n' > /tmp/neiro_neg_naz.$$.nr; \
	  if ./ni /tmp/neiro_neg_naz.$$.nr >/dev/null 2>&1; then \
	    echo "ПРОВАЛ: unneiro принял строку без маркера"; rm -f /tmp/neiro_neg_naz.$$.nr; exit 1; \
	  fi; rm -f /tmp/neiro_neg_naz.$$.nr
	@echo "== R3.4: глубокая рекурсия — чистая ошибка, не segfault"
	@printf 'func rec(n)\n    if n <= 0\n        return 0\n    end\n    return 1 + rec(n - 1)\nend\nprint rec(400)\n' > /tmp/neiro_deep.$$.nr; \
	  ./ni /tmp/neiro_deep.$$.nr > /tmp/neiro_deep.$$.out 2>&1; RC=$$?; \
	  if [ $$RC -eq 0 ] || [ $$RC -ge 128 ]; then \
	    echo "ПРОВАЛ: глубокая рекурсия не дала чистую ошибку (rc=$$RC)"; \
	    cat /tmp/neiro_deep.$$.out; rm -f /tmp/neiro_deep.$$.nr /tmp/neiro_deep.$$.out; exit 1; \
	  fi; \
	  grep -Eq 'переполнение стека значений|слишком глубокая рекурсия' /tmp/neiro_deep.$$.out || { \
	    echo "ПРОВАЛ: нет ожидаемого сообщения о переполнении"; \
	    cat /tmp/neiro_deep.$$.out; rm -f /tmp/neiro_deep.$$.nr /tmp/neiro_deep.$$.out; exit 1; \
	  }; rm -f /tmp/neiro_deep.$$.nr /tmp/neiro_deep.$$.out
	@echo "== upgrade: регресс METRIC отвергается, улучшение принимается"
	@sh tools/upgrade.sh --check-metric 0.005 0.01 || { echo "ПРОВАЛ: улучшение METRIC не принято"; exit 1; }
	@if sh tools/upgrade.sh --check-metric 0.02 0.01; then echo "ПРОВАЛ: регресс METRIC принят"; exit 1; fi
	@if sh tools/upgrade.sh --check-metric 0.01 0.01; then echo "ПРОВАЛ: равный METRIC принят"; exit 1; fi
	@echo "== neiromantik: smoke train/resume/generate"
	@rm -rf /tmp/neiromantik_smoke
	@mkdir -p /tmp/neiromantik_smoke/weights
	@printf 'ababa babaa ababa\n' > /tmp/neiromantik_smoke/corpus.txt
	@./ni models/neiromantik/train.nr /tmp/neiromantik_smoke/corpus.txt 30 /tmp/neiromantik_smoke/weights > /tmp/neiromantik_smoke/out1.txt || { echo "ПРОВАЛ: nano train"; cat /tmp/neiromantik_smoke/out1.txt; exit 1; }
	@grep -q '^RESULT neiromantik' /tmp/neiromantik_smoke/out1.txt || { echo "ПРОВАЛ: nano no RESULT"; cat /tmp/neiromantik_smoke/out1.txt; exit 1; }
	@test -f /tmp/neiromantik_smoke/weights/We.nrw && test -f /tmp/neiromantik_smoke/weights/metric.txt || { echo "ПРОВАЛ: nano no artifacts"; exit 1; }
	@./ni models/neiromantik/train.nr /tmp/neiromantik_smoke/corpus.txt 10 /tmp/neiromantik_smoke/weights resume > /tmp/neiromantik_smoke/out2.txt || { echo "ПРОВАЛ: nano resume"; cat /tmp/neiromantik_smoke/out2.txt; exit 1; }
	@grep -q '^RESULT neiromantik' /tmp/neiromantik_smoke/out2.txt || { echo "ПРОВАЛ: nano resume no RESULT"; cat /tmp/neiromantik_smoke/out2.txt; exit 1; }
	@echo "== neiromantik: eval (воспроизводит val_loss из best/)"
	@i=0; while [ $$i -lt 12 ]; do printf 'ababa babaa ababa\n'; i=$$((i+1)); done > /tmp/neiromantik_smoke/corpus_long.txt
	@./ni models/neiromantik/train.nr /tmp/neiromantik_smoke/corpus_long.txt 5 /tmp/neiromantik_smoke/weights_eval new 16 32 8 > /tmp/neiromantik_smoke/evaltrain.txt 2>&1 || { echo "ПРОВАЛ: eval train"; cat /tmp/neiromantik_smoke/evaltrain.txt; exit 1; }
	@grep -q 'windows= .*val= [1-9]' /tmp/neiromantik_smoke/evaltrain.txt || { echo "ПРОВАЛ: нет val-окон для eval"; cat /tmp/neiromantik_smoke/evaltrain.txt; exit 1; }
	@./ni models/neiromantik/eval.nr /tmp/neiromantik_smoke/weights_eval/best /tmp/neiromantik_smoke/corpus_long.txt val > /tmp/neiromantik_smoke/eval.txt 2>&1 || { echo "ПРОВАЛ: eval"; cat /tmp/neiromantik_smoke/eval.txt; exit 1; }
	@grep -q '^EVAL neiromantik ' /tmp/neiromantik_smoke/eval.txt || { echo "ПРОВАЛ: нет строки EVAL"; cat /tmp/neiromantik_smoke/eval.txt; exit 1; }
	@ev=$$(sed -n 's/.* val_loss= \([0-9.]*\).*/\1/p' /tmp/neiromantik_smoke/eval.txt); mt=$$(cat /tmp/neiromantik_smoke/weights_eval/best/metric.txt); \
	  [ -n "$$ev" ] || { echo "ПРОВАЛ: eval без val_loss"; cat /tmp/neiromantik_smoke/eval.txt; exit 1; }; \
	  awk -v a="$$ev" -v b="$$mt" 'BEGIN{d=a-b; if(d<0)d=-d; exit !(d<0.000001)}' || { \
	    echo "ПРОВАЛ: eval val_loss=$$ev != metric=$$mt"; cat /tmp/neiromantik_smoke/eval.txt; exit 1; }
	@./ni models/neiromantik/eval.nr /tmp/neiromantik_smoke/weights_eval/best /tmp/neiromantik_smoke/corpus_long.txt all 3 > /tmp/neiromantik_smoke/evalall.txt 2>&1 || { echo "ПРОВАЛ: eval all"; cat /tmp/neiromantik_smoke/evalall.txt; exit 1; }
	@grep -q 'EVAL neiromantik split= all .* wins= 3 ' /tmp/neiromantik_smoke/evalall.txt || { echo "ПРОВАЛ: eval all/max_wins"; cat /tmp/neiromantik_smoke/evalall.txt; exit 1; }
	@sh tools/eval.sh --data /tmp/neiromantik_smoke/corpus_long.txt --split val /tmp/neiromantik_smoke/weights_eval/best > /tmp/neiromantik_smoke/evalcmp.txt 2>&1 || { echo "ПРОВАЛ: tools/eval.sh"; cat /tmp/neiromantik_smoke/evalcmp.txt; exit 1; }
	@grep -q '^checkpoint ' /tmp/neiromantik_smoke/evalcmp.txt || { echo "ПРОВАЛ: eval таблица без заголовка"; cat /tmp/neiromantik_smoke/evalcmp.txt; exit 1; }
	@grep -q 'weights_eval/best' /tmp/neiromantik_smoke/evalcmp.txt || { echo "ПРОВАЛ: eval таблица без чекпоинта"; cat /tmp/neiromantik_smoke/evalcmp.txt; exit 1; }
	@echo "== neiromantik: замороженный eval-набор (eval-fixed)"
	@sh tools/freeze_eval.sh --data /tmp/neiromantik_smoke/corpus_long.txt --out /tmp/neiromantik_smoke/frozen --T 8 > /tmp/neiromantik_smoke/frozen.txt 2>&1 || { echo "ПРОВАЛ: freeze_eval"; cat /tmp/neiromantik_smoke/frozen.txt; exit 1; }
	@grep -q '^val=[1-9][0-9]*$$' /tmp/neiromantik_smoke/frozen/eval.manifest || { echo "ПРОВАЛ: manifest без val-окон"; cat /tmp/neiromantik_smoke/frozen/eval.manifest; exit 1; }
	@grep -q '^sha256=[0-9a-f]' /tmp/neiromantik_smoke/frozen/eval.manifest || { echo "ПРОВАЛ: manifest без sha256"; cat /tmp/neiromantik_smoke/frozen/eval.manifest; exit 1; }
	@./ni models/neiromantik/eval.nr /tmp/neiromantik_smoke/weights_eval/best /tmp/neiromantik_smoke/frozen/eval.txt all > /tmp/neiromantik_smoke/evalfixed.txt 2>&1 || { echo "ПРОВАЛ: eval frozen"; cat /tmp/neiromantik_smoke/evalfixed.txt; exit 1; }
	@f1=$$(sed -n 's/.* val_loss= \([0-9.]*\).*/\1/p' /tmp/neiromantik_smoke/eval.txt); f2=$$(sed -n 's/.* val_loss= \([0-9.]*\).*/\1/p' /tmp/neiromantik_smoke/evalfixed.txt); \
	  [ -n "$$f1" ] && [ -n "$$f2" ] || { echo "ПРОВАЛ: eval frozen без val_loss"; exit 1; }; \
	  awk -v a="$$f1" -v b="$$f2" 'BEGIN{d=a-b; if(d<0)d=-d; exit !(d<0.000001)}' || { echo "ПРОВАЛ: eval frozen val_loss $$f2 != val $$f1"; exit 1; }
	@echo "== neiromantik: замороженная модель (freeze_model pack/verify/check)"
	@rm -rf /tmp/neiromantik_smoke/model
	@sh tools/freeze_model.sh --src /tmp/neiromantik_smoke/weights_eval/best --out /tmp/neiromantik_smoke/model --data /tmp/neiromantik_smoke/corpus_long.txt > /tmp/neiromantik_smoke/model_pack.txt 2>&1 || { echo "ПРОВАЛ: freeze_model pack"; cat /tmp/neiromantik_smoke/model_pack.txt; exit 1; }
	@grep -q '^files=18$$' /tmp/neiromantik_smoke/model/model.manifest || { echo "ПРОВАЛ: model manifest files!=18"; cat /tmp/neiromantik_smoke/model/model.manifest; exit 1; }
	@test ! -e /tmp/neiromantik_smoke/model/VWe.nrw || { echo "ПРОВАЛ: V*.nrw попал в замороженную модель"; exit 1; }
	@sh tools/freeze_model.sh --verify --out /tmp/neiromantik_smoke/model > /tmp/neiromantik_smoke/model_verify.txt 2>&1 || { echo "ПРОВАЛ: freeze_model verify"; cat /tmp/neiromantik_smoke/model_verify.txt; exit 1; }
	@sh tools/freeze_model.sh --check --out /tmp/neiromantik_smoke/model --data /tmp/neiromantik_smoke/corpus_long.txt > /tmp/neiromantik_smoke/model_check.txt 2>&1 || { echo "ПРОВАЛ: freeze_model check"; cat /tmp/neiromantik_smoke/model_check.txt; exit 1; }
	@grep -q 'eval OK' /tmp/neiromantik_smoke/model_check.txt || { echo "ПРОВАЛ: model check без eval OK"; cat /tmp/neiromantik_smoke/model_check.txt; exit 1; }
	@printf ' ' >> /tmp/neiromantik_smoke/model/We.nrw
	@if sh tools/freeze_model.sh --verify --out /tmp/neiromantik_smoke/model > /tmp/neiromantik_smoke/model_tamper.txt 2>&1; then echo "ПРОВАЛ: подмена веса не обнаружена"; exit 1; fi
	@grep -q 'ИЗМЕНЁН We.nrw' /tmp/neiromantik_smoke/model_tamper.txt || { echo "ПРОВАЛ: verify не указал изменённый файл"; cat /tmp/neiromantik_smoke/model_tamper.txt; exit 1; }
	@echo "== neiromantik: расширение словаря при resume (F1.3)"
	@rm -rf /tmp/neiromantik_smoke/vexp
	@cp -a /tmp/neiromantik_smoke/weights /tmp/neiromantik_smoke/vexp
	@rm -f /tmp/neiromantik_smoke/vexp/metric.txt
	@printf 'ababa babaa ababa\nxyxy xyxyx yyxx\n' > /tmp/neiromantik_smoke/corpus2.txt
	@./ni models/neiromantik/train.nr /tmp/neiromantik_smoke/corpus2.txt 2 /tmp/neiromantik_smoke/vexp resume > /tmp/neiromantik_smoke/vexp.txt 2>&1 || { echo "ПРОВАЛ: vocab expansion"; cat /tmp/neiromantik_smoke/vexp.txt; exit 1; }
	@grep -q 'vocab expanded: + 2 -> 6' /tmp/neiromantik_smoke/vexp.txt || { echo "ПРОВАЛ: нет расширения словаря"; cat /tmp/neiromantik_smoke/vexp.txt; exit 1; }
	@grep -q 'V=6' /tmp/neiromantik_smoke/vexp/meta.txt || { echo "ПРОВАЛ: meta V не обновлён"; cat /tmp/neiromantik_smoke/vexp/meta.txt; exit 1; }
	@grep -q 'xy' /tmp/neiromantik_smoke/vexp/vocab.txt || { echo "ПРОВАЛ: vocab.txt без новых символов"; cat /tmp/neiromantik_smoke/vexp/vocab.txt; exit 1; }
	@./ni models/neiromantik/generate.nr /tmp/neiromantik_smoke/vexp x 8 > /tmp/neiromantik_smoke/vexpgen.txt || { echo "ПРОВАЛ: generate после расширения"; cat /tmp/neiromantik_smoke/vexpgen.txt; exit 1; }
	@test -s /tmp/neiromantik_smoke/vexpgen.txt || { echo "ПРОВАЛ: пустая генерация после расширения"; exit 1; }
	@./ni models/neiromantik/train.nr /tmp/neiromantik_smoke/corpus2.txt 1 /tmp/neiromantik_smoke/vexp resume > /tmp/neiromantik_smoke/vexp2.txt 2>&1 || { echo "ПРОВАЛ: повторный resume"; cat /tmp/neiromantik_smoke/vexp2.txt; exit 1; }
	@if grep -q 'vocab expanded' /tmp/neiromantik_smoke/vexp2.txt; then echo "ПРОВАЛ: словарь расширен повторно"; cat /tmp/neiromantik_smoke/vexp2.txt; exit 1; fi
	@./ni models/neiromantik/generate.nr /tmp/neiromantik_smoke/weights "a" 8 > /tmp/neiromantik_smoke/gen.txt || { echo "ПРОВАЛ: nano generate"; cat /tmp/neiromantik_smoke/gen.txt; exit 1; }
	@test -s /tmp/neiromantik_smoke/gen.txt || { echo "ПРОВАЛ: nano empty generate"; exit 1; }
	@echo "== neiromantik: runs registry (make runs)"
	@sh tools/runs.sh /tmp/neiromantik_smoke > /tmp/neiromantik_smoke/runs.txt || { echo "ПРОВАЛ: runs"; cat /tmp/neiromantik_smoke/runs.txt; exit 1; }
	@grep -q 'best_ep' /tmp/neiromantik_smoke/runs.txt || { echo "ПРОВАЛ: runs no header"; cat /tmp/neiromantik_smoke/runs.txt; exit 1; }
	@grep -q 'weights' /tmp/neiromantik_smoke/runs.txt || { echo "ПРОВАЛ: runs no entry"; cat /tmp/neiromantik_smoke/runs.txt; exit 1; }
	@awk -F'|' 'NF>=15 {found=1} END{exit !found}' /tmp/neiromantik_smoke/progression.txt || { echo "ПРОВАЛ: реестр без wd/chars"; cat /tmp/neiromantik_smoke/progression.txt; exit 1; }
	@mkdir -p /tmp/neiromantik_smoke/legacy
	@printf 'old/run|1.0|2.500000|12.182|0.1|0.1|3|5|32|32|128|115|0.6.5\n' > /tmp/neiromantik_smoke/legacy/progression.txt
	@sh tools/runs.sh /tmp/neiromantik_smoke/legacy > /tmp/neiromantik_smoke/legacy.txt || { echo "ПРОВАЛ: runs legacy"; cat /tmp/neiromantik_smoke/legacy.txt; exit 1; }
	@grep -q '^run ' /tmp/neiromantik_smoke/legacy.txt || { echo "ПРОВАЛ: runs не читает старые 13 полей"; cat /tmp/neiromantik_smoke/legacy.txt; exit 1; }
	@mkdir -p /tmp/neiromantik_smoke/killed
	@printf 'deadrun|-|2.500000|12.182|0.1|0.1|9|10|32|32|128|115|0.7.0.0|0.001000|100\n' > /tmp/neiromantik_smoke/killed/progression.txt
	@sh tools/runs.sh /tmp/neiromantik_smoke/killed > /tmp/neiromantik_smoke/killed.txt || { echo "ПРОВАЛ: runs killed"; cat /tmp/neiromantik_smoke/killed.txt; exit 1; }
	@grep -qE 'deadrun.*[[:space:]]-[[:space:]]' /tmp/neiromantik_smoke/killed.txt || { echo "ПРОВАЛ: runs время убитого прогона не «-»"; cat /tmp/neiromantik_smoke/killed.txt; exit 1; }
	@echo "== neiromantik: auto_train --plan (ёмкость по корпусу)"
	@sh models/neiromantik/auto_train.sh --plan /tmp/neiromantik_smoke/corpus.txt /tmp/neiromantik_smoke/auto 10 > /tmp/neiromantik_smoke/plan.txt 2>&1 || { echo "ПРОВАЛ: auto_train --plan"; cat /tmp/neiromantik_smoke/plan.txt; exit 1; }
	@grep -q 'auto_train_plan: .*D=32 DFF=128 T=32 wd=0.001' /tmp/neiromantik_smoke/plan.txt || { echo "ПРОВАЛ: auto_train план ёмкости"; cat /tmp/neiromantik_smoke/plan.txt; exit 1; }
	@echo "== neiromantik: auto_train --chunks (конечный прогон)"
	@rm -rf /tmp/neiromantik_smoke/chunks
	@sh models/neiromantik/auto_train.sh --chunks 1 /tmp/neiromantik_smoke/corpus.txt /tmp/neiromantik_smoke/chunks 2 > /tmp/neiromantik_smoke/chunks.txt 2>&1 || { echo "ПРОВАЛ: auto_train --chunks"; cat /tmp/neiromantik_smoke/chunks.txt; exit 1; }
	@grep -q 'auto_train: done, 1 chunk' /tmp/neiromantik_smoke/chunks.txt || { echo "ПРОВАЛ: --chunks не остановился"; cat /tmp/neiromantik_smoke/chunks.txt; exit 1; }
	@grep -q '^RESULT neiromantik' /tmp/neiromantik_smoke/chunks.txt || { echo "ПРОВАЛ: --chunks без RESULT"; cat /tmp/neiromantik_smoke/chunks.txt; exit 1; }
	@echo "== neiromantik: конфиг запуска (--config, приоритет CLI)"
	@mkdir -p /tmp/neiromantik_smoke/cfg
	@printf 'DATA=/tmp/neiromantik_smoke/corpus.txt\nOUT=/tmp/neiromantik_smoke/cfg/out\nCHUNK=2\nCHUNKS=1\nD=16\nDFF=32\nT=8\nWD=0\nSNAP=0\nKEEP=1\n' > /tmp/neiromantik_smoke/cfg.conf
	@sh models/neiromantik/auto_train.sh --config /tmp/neiromantik_smoke/cfg.conf --plan > /tmp/neiromantik_smoke/cfgplan.txt 2>&1 || { echo "ПРОВАЛ: auto_train --config --plan"; cat /tmp/neiromantik_smoke/cfgplan.txt; exit 1; }
	@grep -q 'auto_train_plan: .*cap=explicit D=16 DFF=32 T=8 wd=0 snap=0 keep=1 chunk=2 chunks=1' /tmp/neiromantik_smoke/cfgplan.txt || { echo "ПРОВАЛ: конфиг не применился"; cat /tmp/neiromantik_smoke/cfgplan.txt; exit 1; }
	@sh models/neiromantik/auto_train.sh --config /tmp/neiromantik_smoke/cfg.conf --plan --D 24 > /tmp/neiromantik_smoke/cfgcli.txt 2>&1 || { echo "ПРОВАЛ: auto_train --config --D"; cat /tmp/neiromantik_smoke/cfgcli.txt; exit 1; }
	@grep -q 'auto_train_plan: .*D=24 DFF=32 T=8' /tmp/neiromantik_smoke/cfgcli.txt || { echo "ПРОВАЛ: CLI --D не переопределил конфиг"; cat /tmp/neiromantik_smoke/cfgcli.txt; exit 1; }
	@if grep -q 'D=16 DFF=32' /tmp/neiromantik_smoke/cfgcli.txt; then echo "ПРОВАЛ: конфиг перетёр CLI --D"; cat /tmp/neiromantik_smoke/cfgcli.txt; exit 1; fi
	@NEIROMANTIK_WD=0.5 NEIROMANTIK_SNAP=7 NEIROMANTIK_KEEP=9 sh models/neiromantik/auto_train.sh --config /tmp/neiromantik_smoke/cfg.conf --plan > /tmp/neiromantik_smoke/cfgenv.txt 2>&1 || { echo "ПРОВАЛ: auto_train --config + env"; cat /tmp/neiromantik_smoke/cfgenv.txt; exit 1; }
	@grep -q 'auto_train_plan: .*wd=0 snap=0 keep=1' /tmp/neiromantik_smoke/cfgenv.txt || { echo "ПРОВАЛ: env перетёр конфиг (ожидается конфиг > env)"; cat /tmp/neiromantik_smoke/cfgenv.txt; exit 1; }
	@printf 'BOGUS=1\n' > /tmp/neiromantik_smoke/bad.conf
	@if sh models/neiromantik/auto_train.sh --config /tmp/neiromantik_smoke/bad.conf --plan > /tmp/neiromantik_smoke/bad.txt 2>&1; then echo "ПРОВАЛ: неизвестный ключ конфига принят"; cat /tmp/neiromantik_smoke/bad.txt; exit 1; fi
	@grep -q 'неизвестный ключ' /tmp/neiromantik_smoke/bad.txt || { echo "ПРОВАЛ: нет сообщения о неизвестном ключе"; cat /tmp/neiromantik_smoke/bad.txt; exit 1; }
	@sh models/neiromantik/auto_train.sh --config /tmp/neiromantik_smoke/cfg.conf > /tmp/neiromantik_smoke/cfg.txt 2>&1 || { echo "ПРОВАЛ: auto_train по конфигу"; cat /tmp/neiromantik_smoke/cfg.txt; exit 1; }
	@grep -q '^RESULT neiromantik' /tmp/neiromantik_smoke/cfg.txt || { echo "ПРОВАЛ: конфиг без RESULT"; cat /tmp/neiromantik_smoke/cfg.txt; exit 1; }
	@for k in D=16 Dff=32 T=8 wd=0.000000; do grep -q "$$k" /tmp/neiromantik_smoke/cfg/out/meta.txt || { echo "ПРОВАЛ: meta без $$k"; cat /tmp/neiromantik_smoke/cfg/out/meta.txt; exit 1; }; done
	@echo "== neiromantik: pipeline --config (пути/chunks/force)"
	@rm -rf /tmp/neiromantik_smoke/pcfg && mkdir -p /tmp/neiromantik_smoke/pcfg
	@printf 'ababa babaa ababa\n' > /tmp/neiromantik_smoke/pcfg/data.txt
	@printf 'DATA=/tmp/neiromantik_smoke/pcfg/data.txt\nOUT=/tmp/neiromantik_smoke/pcfg/out\nCHUNK=1\nCHUNKS=1\nD=16\nDFF=32\nT=8\nWD=0\nSNAP=0\nKEEP=1\nINGEST=0\n' > /tmp/neiromantik_smoke/pcfg.conf
	@sh models/neiromantik/pipeline.sh --config /tmp/neiromantik_smoke/pcfg.conf > /tmp/neiromantik_smoke/pcfg1.txt 2>&1 || { echo "ПРОВАЛ: pipeline --config"; cat /tmp/neiromantik_smoke/pcfg1.txt; exit 1; }
	@grep -q '^RESULT neiromantik' /tmp/neiromantik_smoke/pcfg1.txt || { echo "ПРОВАЛ: pipeline --config не обучил"; cat /tmp/neiromantik_smoke/pcfg1.txt; exit 1; }
	@grep -q 'auto_train: done, 1 chunk' /tmp/neiromantik_smoke/pcfg1.txt || { echo "ПРОВАЛ: pipeline --config не учёл CHUNKS"; cat /tmp/neiromantik_smoke/pcfg1.txt; exit 1; }
	@test -f /tmp/neiromantik_smoke/pcfg/out/pipeline.sha || { echo "ПРОВАЛ: pipeline --config без sha"; exit 1; }
	@grep -q 'D=16' /tmp/neiromantik_smoke/pcfg/out/meta.txt || { echo "ПРОВАЛ: pipeline --config не прокинул D"; cat /tmp/neiromantik_smoke/pcfg/out/meta.txt; exit 1; }
	@sh models/neiromantik/pipeline.sh --config /tmp/neiromantik_smoke/pcfg.conf > /tmp/neiromantik_smoke/pcfg2.txt 2>&1 || { echo "ПРОВАЛ: pipeline --config повтор"; cat /tmp/neiromantik_smoke/pcfg2.txt; exit 1; }
	@grep -q 'corpus unchanged' /tmp/neiromantik_smoke/pcfg2.txt || { echo "ПРОВАЛ: pipeline --config не пропустил неизменный корпус"; cat /tmp/neiromantik_smoke/pcfg2.txt; exit 1; }
	@printf 'FORCE=1\n' >> /tmp/neiromantik_smoke/pcfg.conf
	@sh models/neiromantik/pipeline.sh --config /tmp/neiromantik_smoke/pcfg.conf > /tmp/neiromantik_smoke/pcfg3.txt 2>&1 || { echo "ПРОВАЛ: pipeline --config FORCE"; cat /tmp/neiromantik_smoke/pcfg3.txt; exit 1; }
	@grep -q '^== train:' /tmp/neiromantik_smoke/pcfg3.txt || { echo "ПРОВАЛ: pipeline FORCE=1 из конфига не обучил"; cat /tmp/neiromantik_smoke/pcfg3.txt; exit 1; }
	@echo "== neiromantik: pipeline (ingest -> train -> info, повторный запуск пропускает)"
	@rm -rf /tmp/neiromantik_smoke/pipe && mkdir -p /tmp/neiromantik_smoke/pipe/inbox /tmp/neiromantik_smoke/pipe/processed
	@printf 'ababa babaa ababa\n' > /tmp/neiromantik_smoke/pipe/data.txt
	@printf 'hello world\n' > /tmp/neiromantik_smoke/pipe/inbox/n1.txt
	@NEIROMANTIK_INBOX=/tmp/neiromantik_smoke/pipe/inbox NEIROMANTIK_PROCESSED=/tmp/neiromantik_smoke/pipe/processed NEIROMANTIK_CLEAN=/tmp/neiromantik_smoke/pipe/data.clean.txt sh models/neiromantik/pipeline.sh /tmp/neiromantik_smoke/pipe/data.txt /tmp/neiromantik_smoke/pipe/out 2 > /tmp/neiromantik_smoke/pipe1.txt 2>&1 || { echo "ПРОВАЛ: pipeline"; cat /tmp/neiromantik_smoke/pipe1.txt; exit 1; }
	@grep -q 'ingest: .*n1.txt' /tmp/neiromantik_smoke/pipe1.txt || { echo "ПРОВАЛ: pipeline ingest"; cat /tmp/neiromantik_smoke/pipe1.txt; exit 1; }
	@grep -q '^RESULT neiromantik' /tmp/neiromantik_smoke/pipe1.txt || { echo "ПРОВАЛ: pipeline train"; cat /tmp/neiromantik_smoke/pipe1.txt; exit 1; }
	@test -f /tmp/neiromantik_smoke/pipe/out/pipeline.sha || { echo "ПРОВАЛ: pipeline без sha"; exit 1; }
	@test -n "$$(ls -A /tmp/neiromantik_smoke/pipe/processed)" || { echo "ПРОВАЛ: ingest не перенёс файл"; exit 1; }
	@grep -q '^hello world$$' /tmp/neiromantik_smoke/pipe/data.txt || { echo "ПРОВАЛ: ingest не дописал корпус"; cat /tmp/neiromantik_smoke/pipe/data.txt; exit 1; }
	@NEIROMANTIK_INBOX=/tmp/neiromantik_smoke/pipe/inbox NEIROMANTIK_PROCESSED=/tmp/neiromantik_smoke/pipe/processed NEIROMANTIK_CLEAN=/tmp/neiromantik_smoke/pipe/data.clean.txt sh models/neiromantik/pipeline.sh /tmp/neiromantik_smoke/pipe/data.txt /tmp/neiromantik_smoke/pipe/out 2 > /tmp/neiromantik_smoke/pipe2.txt 2>&1 || { echo "ПРОВАЛ: pipeline повтор"; cat /tmp/neiromantik_smoke/pipe2.txt; exit 1; }
	@grep -q 'corpus unchanged' /tmp/neiromantik_smoke/pipe2.txt || { echo "ПРОВАЛ: pipeline не пропустил неизменный корпус"; cat /tmp/neiromantik_smoke/pipe2.txt; exit 1; }
	@NEIROMANTIK_INBOX=/tmp/neiromantik_smoke/pipe/inbox NEIROMANTIK_PROCESSED=/tmp/neiromantik_smoke/pipe/processed NEIROMANTIK_CLEAN=/tmp/neiromantik_smoke/pipe/data.clean.txt sh models/neiromantik/pipeline.sh --force /tmp/neiromantik_smoke/pipe/data.txt /tmp/neiromantik_smoke/pipe/out 2 > /tmp/neiromantik_smoke/pipe3.txt 2>&1 || { echo "ПРОВАЛ: pipeline --force"; cat /tmp/neiromantik_smoke/pipe3.txt; exit 1; }
	@grep -q '^== train:' /tmp/neiromantik_smoke/pipe3.txt || { echo "ПРОВАЛ: --force не обучил"; cat /tmp/neiromantik_smoke/pipe3.txt; exit 1; }
	@echo "== neiromantik: clean/dedup corpus"
	@printf 'a\nb\na\n\nab\n' > /tmp/neiromantik_smoke/dup.txt
	@./ni models/neiromantik/clean.nr /tmp/neiromantik_smoke/dup.txt /tmp/neiromantik_smoke/dup.clean.txt > /tmp/neiromantik_smoke/clean.txt 2>&1 || { echo "ПРОВАЛ: clean.nr"; cat /tmp/neiromantik_smoke/clean.txt; exit 1; }
	@grep -q 'kept= 3 dups= 1' /tmp/neiromantik_smoke/clean.txt || { echo "ПРОВАЛ: clean counts"; cat /tmp/neiromantik_smoke/clean.txt; exit 1; }
	@test "$$(grep -c '^a$$' /tmp/neiromantik_smoke/dup.clean.txt)" = "1" || { echo "ПРОВАЛ: clean dedup a"; cat /tmp/neiromantik_smoke/dup.clean.txt; exit 1; }
	@test "$$(grep -c '^ab$$' /tmp/neiromantik_smoke/dup.clean.txt)" = "1" || { echo "ПРОВАЛ: clean keeps ab"; cat /tmp/neiromantik_smoke/dup.clean.txt; exit 1; }
	@echo "== neiromantik: corpus_stats (измеримая насыщенность)"
	@./ni models/neiromantik/corpus_stats.nr /tmp/neiromantik_smoke/dup.txt > /tmp/neiromantik_smoke/stats.txt 2>&1 || { echo "ПРОВАЛ: corpus_stats"; cat /tmp/neiromantik_smoke/stats.txt; exit 1; }
	@grep -q 'nonblank= 4 .* uniq_lines= 3 .* dup_lines= 1 ' /tmp/neiromantik_smoke/stats.txt || { echo "ПРОВАЛ: corpus_stats dup_lines"; cat /tmp/neiromantik_smoke/stats.txt; exit 1; }
	@./ni models/neiromantik/corpus_stats.nr /tmp/neiromantik_smoke/dup.clean.txt > /tmp/neiromantik_smoke/stats_clean.txt 2>&1 || { echo "ПРОВАЛ: corpus_stats clean"; cat /tmp/neiromantik_smoke/stats_clean.txt; exit 1; }
	@grep -q 'dup_lines= 0 ' /tmp/neiromantik_smoke/stats_clean.txt || { echo "ПРОВАЛ: corpus_stats clean dup"; cat /tmp/neiromantik_smoke/stats_clean.txt; exit 1; }
	@echo "== neiromantik: mathgen (математический корпус: 15 разделов, детерминизм)"
	@./ni models/neiromantik/mathgen.nr /tmp/neiromantik_smoke/math.txt 150 > /tmp/neiromantik_smoke/mathgen.txt 2>&1 || { echo "ПРОВАЛ: mathgen"; cat /tmp/neiromantik_smoke/mathgen.txt; exit 1; }
	@test "$$(grep -c '^Q: .* A: .*$$' /tmp/neiromantik_smoke/math.txt)" = "150" || { echo "ПРОВАЛ: mathgen lines"; wc -l /tmp/neiromantik_smoke/math.txt; exit 1; }
	@./ni models/neiromantik/mathgen.nr /tmp/neiromantik_smoke/math2.txt 150 >/dev/null 2>&1
	@cmp -s /tmp/neiromantik_smoke/math.txt /tmp/neiromantik_smoke/math2.txt || { echo "ПРОВАЛ: mathgen не детерминирован"; exit 1; }
	@for pat in '2+2=4' '10-3=7' '3*4=12' '12/4=3' '2^3=8' 'sqrt(9)' 'd/dx x^3' 'int x^2' 'log(1000)' 'sin(0)' '2x=10' '% of' '1/4+' 'lim(x->1)' '|1 0;0 2|' 'avg(2,4)' '2+3*4=14' '2*3-4=2' '(2+3)*4=20' '2*(5-3)=4' '-2+5=3' '10-2-3=5'; do grep -q -F -- "$$pat" /tmp/neiromantik_smoke/math.txt || { echo "ПРОВАЛ: mathgen нет раздела $$pat"; exit 1; }; done
	@! grep -q 'A: $$' /tmp/neiromantik_smoke/math.txt || { echo "ПРОВАЛ: mathgen пустой ответ"; exit 1; }
	@echo "== neiromantik: mathgen plain + math tool (100% на held-out)"
	@./ni models/neiromantik/mathgen.nr /tmp/neiromantik_smoke/math_plain.txt 150 777013 plain > /tmp/neiromantik_smoke/math_plain_gen.txt 2>&1 || { echo "ПРОВАЛ: mathgen plain"; cat /tmp/neiromantik_smoke/math_plain_gen.txt; exit 1; }
	@./ni models/neiromantik/mathgen.nr /tmp/neiromantik_smoke/math_plain2.txt 150 777013 plain >/dev/null 2>&1
	@cmp -s /tmp/neiromantik_smoke/math_plain.txt /tmp/neiromantik_smoke/math_plain2.txt || { echo "ПРОВАЛ: mathgen plain не детерминирован"; exit 1; }
	@test "$$(grep -c '^[^Q].*=' /tmp/neiromantik_smoke/math_plain.txt)" = "150" || { echo "ПРОВАЛ: mathgen plain lines"; wc -l /tmp/neiromantik_smoke/math_plain.txt; exit 1; }
	@! grep -q '^Q: ' /tmp/neiromantik_smoke/math_plain.txt || { echo "ПРОВАЛ: plain содержит Q/A"; exit 1; }
	@./ni models/neiromantik/mathbench.nr - 150 777013 1 > /tmp/neiromantik_smoke/mathbench.txt 2>&1 || { echo "ПРОВАЛ: mathbench"; cat /tmp/neiromantik_smoke/mathbench.txt; exit 1; }
	@grep -q 'MATHBENCH accuracy= 1  right= 150  total= 150' /tmp/neiromantik_smoke/mathbench.txt || { echo "ПРОВАЛ: mathbench accuracy"; cat /tmp/neiromantik_smoke/mathbench.txt; exit 1; }
	@for s in 0 1 2 3 4 5 6 7 8 9 10 11 12 13 14; do grep -q "section=$$s .* right= 10 / 10" /tmp/neiromantik_smoke/mathbench.txt || { echo "ПРОВАЛ: mathbench section $$s"; cat /tmp/neiromantik_smoke/mathbench.txt; exit 1; }; done
	@echo "== neiromantik: math tool — парсер (приоритеты/скобки/унарный минус/цепочки)"
	@for t in '2+3*4=14' '(2+3)*4=20' '-5+3=-2' '10-2-3=5' '2^3^2=512' '-2^2=-4' '12/4/3=1' '2*-3=-6' '((2+3)*(4-1))=15' '7/2=3.5' '2+3*4-6/2=11'; do \
	  ./ni models/neiromantik/generate.nr - "$${t%=*}=" 0 0 0 0 -1 0 8 1 > /tmp/neiromantik_smoke/mt.txt 2>&1 || { echo "ПРОВАЛ: math tool $$t"; cat /tmp/neiromantik_smoke/mt.txt; exit 1; }; \
	  head -1 /tmp/neiromantik_smoke/mt.txt | grep -qxF -- "$$t" || { echo "ПРОВАЛ: math tool ответ $$t"; cat /tmp/neiromantik_smoke/mt.txt; exit 1; }; \
	done
	@./ni models/neiromantik/generate.nr - '2+3*4=?' 0 0 0 0 -1 0 8 1 > /tmp/neiromantik_smoke/mtq.txt 2>&1 || { echo "ПРОВАЛ: math tool ?"; cat /tmp/neiromantik_smoke/mtq.txt; exit 1; }
	@head -1 /tmp/neiromantik_smoke/mtq.txt | grep -qxF -- '2+3*4=?14' || { echo "ПРОВАЛ: math tool срез ?"; cat /tmp/neiromantik_smoke/mtq.txt; exit 1; }
	@echo "== neiromantik: math tool — НОД/НОК, факториал, Фибоначчи, корни, детерминант"
	@for t in 'gcd(12,18)=6' 'lcm(4,6)=12' '5!=120' '0!=1' 'fib(10)=55' 'roots(x^2-5x+6)=2,3' '|2 3;1 4|=5' '|1 0;0 2|=2'; do \
	  ./ni models/neiromantik/generate.nr - "$${t%=*}=" 0 0 0 0 -1 0 8 1 > /tmp/neiromantik_smoke/mtx.txt 2>&1 || { echo "ПРОВАЛ: math tool $$t"; cat /tmp/neiromantik_smoke/mtx.txt; exit 1; }; \
	  head -1 /tmp/neiromantik_smoke/mtx.txt | grep -qxF -- "$$t" || { echo "ПРОВАЛ: math tool ответ $$t"; cat /tmp/neiromantik_smoke/mtx.txt; exit 1; }; \
	done
	@for t in 'd/dx 3x^4:12x^3' 'int 3x^2 dx:x^3' 'd/dx x^3:3x^2' 'int x^2 dx:x^3/3'; do \
	  p="$${t%%:*}"; want="$${p}$${t#*:}"; \
	  ./ni models/neiromantik/generate.nr - "$$p" 0 0 0 0 -1 0 8 1 > /tmp/neiromantik_smoke/mtd.txt 2>&1 || { echo "ПРОВАЛ: math tool $$p"; cat /tmp/neiromantik_smoke/mtd.txt; exit 1; }; \
	  head -1 /tmp/neiromantik_smoke/mtd.txt | grep -qxF -- "$$want" || { echo "ПРОВАЛ: math tool ответ $$p"; cat /tmp/neiromantik_smoke/mtd.txt; exit 1; }; \
	done
	@echo "== neiromantik: math tool — анализ (табличные производные/интегралы/пределы)"
	@for t in 'd/dx sin(x):cos(x)' 'd/dx cos(x):-sin(x)' 'd/dx exp(x):exp(x)' 'd/dx ln(x):1/x' 'int 1/x dx:ln(x)+C' 'int exp(x) dx:exp(x)+C' 'int sin(x) dx:-cos(x)+C' 'int cos(x) dx:sin(x)+C' 'lim(x->0) sin(x)/x:1' 'lim(x->0) (1+x)^(1/x):e' 'lim(n->inf) (1+1/n)^n:e'; do \
	  p="$${t%%:*}"; want="$${p}$${t#*:}"; \
	  ./ni models/neiromantik/generate.nr - "$$p" 0 0 0 0 -1 0 8 1 > /tmp/neiromantik_smoke/mta.txt 2>&1 || { echo "ПРОВАЛ: math analysis tool $$p"; cat /tmp/neiromantik_smoke/mta.txt; exit 1; }; \
	  head -1 /tmp/neiromantik_smoke/mta.txt | grep -qxF -- "$$want" || { echo "ПРОВАЛ: math analysis ответ $$p"; cat /tmp/neiromantik_smoke/mta.txt; exit 1; }; \
	done
	@echo "== neiromantik: mathanalysis.core — символы V=215 и границы окна 128"
	@python3 tools/check_corpus.py models/neiromantik/mathanalysis.core.txt kokan/weights/neiromantik-v0.2/best/vocab.txt 128 > /tmp/neiromantik_smoke/mta_corpus.txt 2>&1 || { echo "ПРОВАЛ: mathanalysis.core"; cat /tmp/neiromantik_smoke/mta_corpus.txt; exit 1; }
	@grep -q 'CORPUS OK' /tmp/neiromantik_smoke/mta_corpus.txt || { echo "ПРОВАЛ: mathanalysis.core verified"; cat /tmp/neiromantik_smoke/mta_corpus.txt; exit 1; }
	@echo "== neiromantik: prog tool — сложность, системы счисления, строки"
	@for t in 'Что такое алгоритм?|Алгоритм - конечная последовательность шагов.' 'ops(linear,100)|100' 'ops(log,1024)|10' 'ops(quadratic,10)|100' 'ops(nlog,100)|600' 'bin(10)|1010' 'hex(255)|FF' 'frombin(1010)|10' 'rev(abcdef)|fedcba'; do \
	  p="$${t%%|*}"; want="$${p} $${t#*|}"; \
	  ./ni models/neiromantik/generate.nr - "$$p" 0 0 0 0 -1 0 8 1 > /tmp/neiromantik_smoke/prog.txt 2>&1 || { echo "ПРОВАЛ: prog tool $$t"; cat /tmp/neiromantik_smoke/prog.txt; exit 1; }; \
	  head -1 /tmp/neiromantik_smoke/prog.txt | grep -qxF -- "$$want" || { echo "ПРОВАЛ: prog ответ $$t"; cat /tmp/neiromantik_smoke/prog.txt; exit 1; }; \
	done
	@python3 tools/check_corpus.py models/neiromantik/prog.core.txt kokan/weights/neiromantik-v0.11/best/vocab.txt 128 > /tmp/neiromantik_smoke/prog_corpus.txt 2>&1 || { echo "ПРОВАЛ: prog.core"; cat /tmp/neiromantik_smoke/prog_corpus.txt; exit 1; }
	@grep -q 'CORPUS OK' /tmp/neiromantik_smoke/prog_corpus.txt || { echo "ПРОВАЛ: prog.core verified"; cat /tmp/neiromantik_smoke/prog_corpus.txt; exit 1; }
	@echo "== neiromantik: mech tool — сопромат, гидро- и аэродинамика"
	@for t in 'sigma(10,2)|5' 'Wrect(2,3)|3' 'sigmaM(60,6)|10' 'qdyn(2,3)|9' 'contin(4,3,2)|6' 'Re(2,3,4,6)|4' 'Lift(1,2,3,4)|24' 'Drag(1,2,3,0.5)|3' 'dP(0.02,10,0.1,2,3)|18' 'Что такое число Рейнольдса?|Рейнольдс - отношение инерции к вязкости.'; do \
	  p="$${t%%|*}"; want="$${p} $${t#*|}"; \
	  ./ni models/neiromantik/generate.nr - "$$p" 0 0 0 0 -1 0 8 1 > /tmp/neiromantik_smoke/mech.txt 2>&1 || { echo "ПРОВАЛ: mech tool $$t"; cat /tmp/neiromantik_smoke/mech.txt; exit 1; }; \
	  head -1 /tmp/neiromantik_smoke/mech.txt | grep -qxF -- "$$want" || { echo "ПРОВАЛ: mech ответ $$t"; cat /tmp/neiromantik_smoke/mech.txt; exit 1; }; \
	done
	@python3 tools/check_corpus.py models/neiromantik/mech.core.txt kokan/weights/neiromantik-v0.11/best/vocab.txt 128 > /tmp/neiromantik_smoke/mech_corpus.txt 2>&1 || { echo "ПРОВАЛ: mech.core"; cat /tmp/neiromantik_smoke/mech_corpus.txt; exit 1; }
	@grep -q 'CORPUS OK' /tmp/neiromantik_smoke/mech_corpus.txt || { echo "ПРОВАЛ: mech.core verified"; cat /tmp/neiromantik_smoke/mech_corpus.txt; exit 1; }
	@echo "== neiromantik: gamete tool — кибернетика и теория игр, равновесия"
	@for t in 'Что такое равновесие Нэша?|Равновесие Нэша - профиль, где никто не выиграет от одностороннего изменения.' 'control(2,3)|6' 'error(10,4)|6' 'feedback(1)|устойчиво' 'feedback(3)|неустойчиво' 'nash(2,0,0,1,2,0,0,1)|(0,0) (1,1)' 'dom(3,3,2,2)|стратегия 0 доминирует' 'zerosum(1,-1,-1,1,-1,1,1,-1)|игра с нулевой суммой'; do \
	  p="$${t%%|*}"; want="$${p} $${t#*|}"; \
	  ./ni models/neiromantik/generate.nr - "$$p" 0 0 0 0 -1 0 8 1 > /tmp/neiromantik_smoke/gt.txt 2>&1 || { echo "ПРОВАЛ: gamete tool $$t"; cat /tmp/neiromantik_smoke/gt.txt; exit 1; }; \
	  head -1 /tmp/neiromantik_smoke/gt.txt | grep -qxF -- "$$want" || { echo "ПРОВАЛ: gamete ответ $$t"; cat /tmp/neiromantik_smoke/gt.txt; exit 1; }; \
	done
	@python3 tools/check_corpus.py models/neiromantik/gt.core.txt kokan/weights/neiromantik-v0.11/best/vocab.txt 128 > /tmp/neiromantik_smoke/gt_corpus.txt 2>&1 || { echo "ПРОВАЛ: gt.core"; cat /tmp/neiromantik_smoke/gt_corpus.txt; exit 1; }
	@grep -q 'CORPUS OK' /tmp/neiromantik_smoke/gt_corpus.txt || { echo "ПРОВАЛ: gt.core verified"; cat /tmp/neiromantik_smoke/gt_corpus.txt; exit 1; }
	@echo "== neiromantik: oratio tool — ораторское искусство, приёмы и планы"
	@for t in 'Что такое ораторское искусство?|Ораторское искусство - умение убеждать словом.' 'device(метафора)|перенос значения по сходству' 'device(антитеза)|противопоставление' 'plan(политическая)|проблема, позиция, аргументы, опровержение, призыв' 'structure|вступление, тезис, аргументы, опровержение, заключение' 'разбор(Друзья! Почему мы здесь?)|вопросы=1 восклицания=1 слов~4'; do \
	  p="$${t%%|*}"; want="$${p} $${t#*|}"; \
	  ./ni models/neiromantik/generate.nr - "$$p" 0 0 0 0 -1 0 8 1 > /tmp/neiromantik_smoke/oratio.txt 2>&1 || { echo "ПРОВАЛ: oratio tool $$t"; cat /tmp/neiromantik_smoke/oratio.txt; exit 1; }; \
	  head -1 /tmp/neiromantik_smoke/oratio.txt | grep -qxF -- "$$want" || { echo "ПРОВАЛ: oratio ответ $$t"; cat /tmp/neiromantik_smoke/oratio.txt; exit 1; }; \
	done
	@python3 tools/check_corpus.py models/neiromantik/oratory.core.txt kokan/weights/neiromantik-v0.11/best/vocab.txt 128 > /tmp/neiromantik_smoke/oratio_corpus.txt 2>&1 || { echo "ПРОВАЛ: oratory.core"; cat /tmp/neiromantik_smoke/oratio_corpus.txt; exit 1; }
	@grep -q 'CORPUS OK' /tmp/neiromantik_smoke/oratio_corpus.txt || { echo "ПРОВАЛ: oratory.core verified"; cat /tmp/neiromantik_smoke/oratio_corpus.txt; exit 1; }
	@echo "== neiromantik: soc tool — социология и политология, точные ответы"
	@for t in 'Что такое социология?|Социология - наука об обществе и его развитии.' 'Что такое власть?|Власть - способность влиять на поведение других.' 'Что такое демократия?|Демократия - власть народа через выборы.' 'class(демократия)|форма правления' 'class(семья)|социальный институт' 'class(государство)|политический институт'; do \
	  p="$${t%%|*}"; want="$${p} $${t#*|}"; \
	  ./ni models/neiromantik/generate.nr - "$$p" 0 0 0 0 -1 0 8 1 > /tmp/neiromantik_smoke/soc.txt 2>&1 || { echo "ПРОВАЛ: soc tool $$t"; cat /tmp/neiromantik_smoke/soc.txt; exit 1; }; \
	  head -1 /tmp/neiromantik_smoke/soc.txt | grep -qxF -- "$$want" || { echo "ПРОВАЛ: soc ответ $$t"; cat /tmp/neiromantik_smoke/soc.txt; exit 1; }; \
	done
	@python3 tools/check_corpus.py models/neiromantik/soc.core.txt kokan/weights/neiromantik-v0.11/best/vocab.txt 128 > /tmp/neiromantik_smoke/soc_corpus.txt 2>&1 || { echo "ПРОВАЛ: soc.core"; cat /tmp/neiromantik_smoke/soc_corpus.txt; exit 1; }
	@grep -q 'CORPUS OK' /tmp/neiromantik_smoke/soc_corpus.txt || { echo "ПРОВАЛ: soc.core verified"; cat /tmp/neiromantik_smoke/soc_corpus.txt; exit 1; }
	@echo "== neiromantik: logic tool — булевы операции и правила вывода"
	@for t in 'and(1,0)|0' 'and(1,1)|1' 'or(0,0)|0' 'or(0,1)|1' 'not(1)|0' 'not(0)|1' 'impl(1,0)|0' 'impl(0,0)|1' 'xor(1,1)|0' 'xor(0,1)|1' 'eqv(1,1)|1' 'eqv(1,0)|0' 'MP|верно: модус поненс' 'MT|верно: модус толленс' 'AC|ошибка: утверждение следствия' 'DA|ошибка: отрицание основания'; do \
	  p="$${t%%|*}"; want="$${p} $${t#*|}"; \
	  ./ni models/neiromantik/generate.nr - "$$p" 0 0 0 0 -1 0 8 1 > /tmp/neiromantik_smoke/logic.txt 2>&1 || { echo "ПРОВАЛ: logic tool $$t"; cat /tmp/neiromantik_smoke/logic.txt; exit 1; }; \
	  head -1 /tmp/neiromantik_smoke/logic.txt | grep -qxF -- "$$want" || { echo "ПРОВАЛ: logic ответ $$t"; cat /tmp/neiromantik_smoke/logic.txt; exit 1; }; \
	done
	@python3 tools/check_corpus.py models/neiromantik/logic.core.txt kokan/weights/neiromantik-v0.11/best/vocab.txt 128 > /tmp/neiromantik_smoke/logic_corpus.txt 2>&1 || { echo "ПРОВАЛ: logic.core"; cat /tmp/neiromantik_smoke/logic_corpus.txt; exit 1; }
	@grep -q 'CORPUS OK' /tmp/neiromantik_smoke/logic_corpus.txt || { echo "ПРОВАЛ: logic.core verified"; cat /tmp/neiromantik_smoke/logic_corpus.txt; exit 1; }
	@echo "== neiromantik: physics tool — формулы механики/электричества/теплоты"
	@for t in 'Fma(2,3)|6' 'vst(100,4)|25' 'Ekmv(2,3)|9' 'Epmgh(2,10,3)|60' 'PFs(5,4)|20' 'Nt(100,5)|20' 'PFS(20,4)|5' 'UIR(2,3)|6' 'RUI(12,3)|4' 'QcmT(2,3,4)|24' 'Wmg(2,10)|20' 'Imvt(2,3,4)|1.5'; do \
	  p="$${t%%|*}"; want="$${p}$${t#*|}"; \
	  ./ni models/neiromantik/generate.nr - "$$p" 0 0 0 0 -1 0 8 1 > /tmp/neiromantik_smoke/phys.txt 2>&1 || { echo "ПРОВАЛ: physics tool $$t"; cat /tmp/neiromantik_smoke/phys.txt; exit 1; }; \
	  head -1 /tmp/neiromantik_smoke/phys.txt | grep -qxF -- "$$want" || { echo "ПРОВАЛ: physics ответ $$t"; cat /tmp/neiromantik_smoke/phys.txt; exit 1; }; \
	done
	@python3 tools/check_corpus.py models/neiromantik/physics.core.txt kokan/weights/neiromantik-v0.11/best/vocab.txt 128 > /tmp/neiromantik_smoke/phys_corpus.txt 2>&1 || { echo "ПРОВАЛ: physics.core"; cat /tmp/neiromantik_smoke/phys_corpus.txt; exit 1; }
	@grep -q 'CORPUS OK' /tmp/neiromantik_smoke/phys_corpus.txt || { echo "ПРОВАЛ: physics.core verified"; cat /tmp/neiromantik_smoke/phys_corpus.txt; exit 1; }
	@echo "== neiromantik: enru tool — двунаправленный перевод частых фраз"
	@for t in 'Переведи на английский: Привет!|Hello!' 'Translate to Russian: Hello!|Привет!' 'Переведи на английский: Что такое производная?|What is a derivative?' 'Translate to Russian: The derivative is the rate of change.|Производная - скорость изменения.'; do \
	  p="$${t%%|*}"; want="$${p}$${t#*|}"; \
	  ./ni models/neiromantik/generate.nr - "$$p" 0 0 0 0 -1 0 8 1 1 > /tmp/neiromantik_smoke/enru.txt 2>&1 || { echo "ПРОВАЛ: enru tool $$p"; cat /tmp/neiromantik_smoke/enru.txt; exit 1; }; \
	  head -1 /tmp/neiromantik_smoke/enru.txt | grep -qxF -- "$$want" || { echo "ПРОВАЛ: enru tool ответ $$p"; cat /tmp/neiromantik_smoke/enru.txt; exit 1; }; \
	done
	@python3 tools/check_corpus.py models/neiromantik/enru.core.txt kokan/weights/neiromantik-v0.11/best/vocab.txt 128 > /tmp/neiromantik_smoke/enru_corpus.txt 2>&1 || { echo "ПРОВАЛ: enru.core"; cat /tmp/neiromantik_smoke/enru_corpus.txt; exit 1; }
	@grep -q 'CORPUS OK' /tmp/neiromantik_smoke/enru_corpus.txt || { echo "ПРОВАЛ: enru.core verified"; cat /tmp/neiromantik_smoke/enru_corpus.txt; exit 1; }
	@echo "== neiromantik: math tool — реплики с '!' и символьные аргументы не перехватываются"
	@for p in 'Пока!' 'Привет!' 'Спасибо!' 'sin(x)' 'cos(x)' 'sqrt(x)' 'log(x)'; do \
	  ./ni models/neiromantik/generate.nr /tmp/neiromantik_smoke/weights "$$p" 8 0 0 0 42 0 8 1 1 > /tmp/neiromantik_smoke/mtb.txt 2>&1 || { echo "ПРОВАЛ: tool fallback $$p"; cat /tmp/neiromantik_smoke/mtb.txt; exit 1; }; \
	  head -1 /tmp/neiromantik_smoke/mtb.txt | grep -qxF -- "$$p" || { echo "ПРОВАЛ: tool перехватил $$p"; cat /tmp/neiromantik_smoke/mtb.txt; exit 1; }; \
	done
	@echo "== neiromantik: math tool — негативы (fallback на LM, без падения)"
	@./ni models/neiromantik/generate.nr /tmp/neiromantik_smoke/weights '2+*3=' 4 0 0 0 -1 0 8 1 > /tmp/neiromantik_smoke/mfb1.txt 2>&1 || { echo "ПРОВАЛ: fallback 2+*3"; cat /tmp/neiromantik_smoke/mfb1.txt; exit 1; }
	@grep -q '^2+\*3=' /tmp/neiromantik_smoke/mfb1.txt || { echo "ПРОВАЛ: fallback 2+*3 без промпта"; cat /tmp/neiromantik_smoke/mfb1.txt; exit 1; }
	@test "$$(wc -c < /tmp/neiromantik_smoke/mfb1.txt)" -ge 10 || { echo "ПРОВАЛ: fallback 2+*3 без генерации"; cat /tmp/neiromantik_smoke/mfb1.txt; exit 1; }
	@./ni models/neiromantik/generate.nr /tmp/neiromantik_smoke/weights '1/0=' 4 0 0 0 -1 0 8 1 > /tmp/neiromantik_smoke/mfb2.txt 2>&1 || { echo "ПРОВАЛ: деление на ноль"; cat /tmp/neiromantik_smoke/mfb2.txt; exit 1; }
	@test "$$(wc -c < /tmp/neiromantik_smoke/mfb2.txt)" -ge 9 || { echo "ПРОВАЛ: 1/0 без fallback-генерации"; cat /tmp/neiromantik_smoke/mfb2.txt; exit 1; }
	@opens=$$(printf '%30s' | tr ' ' '('); closes=$$(printf '%30s' | tr ' ' ')'); \
	  ./ni models/neiromantik/generate.nr /tmp/neiromantik_smoke/weights "$${opens}2$${closes}=" 4 0 0 0 -1 0 8 1 > /tmp/neiromantik_smoke/mfb3.txt 2>&1 || { echo "ПРОВАЛ: глубокие скобки не должны падать"; cat /tmp/neiromantik_smoke/mfb3.txt; exit 1; }; \
	  test "$$(wc -c < /tmp/neiromantik_smoke/mfb3.txt)" -ge 67 || { echo "ПРОВАЛ: глубокие скобки без fallback"; cat /tmp/neiromantik_smoke/mfb3.txt; exit 1; }
	@echo "== neiromantik: weight decay (NEIROMANTIK_WD)"
	@NEIROMANTIK_WD=0.01 ./ni models/neiromantik/train.nr /tmp/neiromantik_smoke/corpus.txt 1 /tmp/neiromantik_smoke/wd new 16 32 8 > /tmp/neiromantik_smoke/wd.txt 2>&1 || { echo "ПРОВАЛ: nano wd"; cat /tmp/neiromantik_smoke/wd.txt; exit 1; }
	@grep -q 'wd= 0.010000' /tmp/neiromantik_smoke/wd.txt || { echo "ПРОВАЛ: wd не применён"; cat /tmp/neiromantik_smoke/wd.txt; exit 1; }
	@grep -q 'wd=0.010000' /tmp/neiromantik_smoke/wd/meta.txt || { echo "ПРОВАЛ: wd нет в meta"; cat /tmp/neiromantik_smoke/wd/meta.txt; exit 1; }
	@./ni models/neiromantik/train.nr /tmp/neiromantik_smoke/corpus.txt 1 /tmp/neiromantik_smoke/wd resume > /tmp/neiromantik_smoke/wdresume.txt 2>&1 || { echo "ПРОВАЛ: nano wd resume"; cat /tmp/neiromantik_smoke/wdresume.txt; exit 1; }
	@grep -q 'inherited wd= 0.010000' /tmp/neiromantik_smoke/wdresume.txt || { echo "ПРОВАЛ: wd не наследуется"; cat /tmp/neiromantik_smoke/wdresume.txt; exit 1; }
	@NEIROMANTIK_WD=0.005 ./ni models/neiromantik/train.nr /tmp/neiromantik_smoke/corpus.txt 1 /tmp/neiromantik_smoke/wd resume > /tmp/neiromantik_smoke/wdoverride.txt 2>&1 || { echo "ПРОВАЛ: nano wd override"; cat /tmp/neiromantik_smoke/wdoverride.txt; exit 1; }
	@grep -q 'wd= 0.005000' /tmp/neiromantik_smoke/wdoverride.txt || { echo "ПРОВАЛ: env не переопределяет wd"; cat /tmp/neiromantik_smoke/wdoverride.txt; exit 1; }
	@echo "== neiromantik: оптимизатор momentum/LR/clip и полный resume (F2.1-F2.3)"
	@for k in loss= val_loss= acc= val_acc= ppl= eta0= momentum= grad_clip= wd= train_windows= val_windows= ni_version=; do grep -q "$$k" /tmp/neiromantik_smoke/wd/best/meta.txt || { echo "ПРОВАЛ: best/meta без $$k"; cat /tmp/neiromantik_smoke/wd/best/meta.txt; exit 1; }; done
	@./ni models/neiromantik/train.nr /tmp/neiromantik_smoke/corpus.txt 2 /tmp/neiromantik_smoke/mom0 new 16 32 8 0.05 0 > /tmp/neiromantik_smoke/mom0.txt 2>&1 || { echo "ПРОВАЛ: momentum=0"; cat /tmp/neiromantik_smoke/mom0.txt; exit 1; }
	@./ni models/neiromantik/train.nr /tmp/neiromantik_smoke/corpus.txt 2 /tmp/neiromantik_smoke/mom9 new 16 32 8 0.05 0.9 > /tmp/neiromantik_smoke/mom9.txt 2>&1 || { echo "ПРОВАЛ: momentum=0.9"; cat /tmp/neiromantik_smoke/mom9.txt; exit 1; }
	@test -f /tmp/neiromantik_smoke/mom9/best/VWe.nrw || { echo "ПРОВАЛ: нет состояния оптимизатора VWe"; exit 1; }
	@v0=$$(grep '^RESULT' /tmp/neiromantik_smoke/mom0.txt | sed -n 's/.* val_loss= \([0-9.]*\).*/\1/p'); v9=$$(grep '^RESULT' /tmp/neiromantik_smoke/mom9.txt | sed -n 's/.* val_loss= \([0-9.]*\).*/\1/p'); \
	  [ -n "$$v0" ] && [ -n "$$v9" ] || { echo "ПРОВАЛ: RESULTS без val_loss"; exit 1; }; \
	  awk -v a="$$v0" -v b="$$v9" 'BEGIN{d=a-b; if(d<0)d=-d; exit !(d>0.000001)}' || { echo "ПРОВАЛ: momentum не влияет ($$v0 vs $$v9)"; exit 1; }
	@./ni models/neiromantik/train.nr /tmp/neiromantik_smoke/corpus.txt 1 /tmp/neiromantik_smoke/mom0 best > /tmp/neiromantik_smoke/momres.txt 2>&1 || { echo "ПРОВАЛ: resume из best"; cat /tmp/neiromantik_smoke/momres.txt; exit 1; }
	@grep -q 'inherited momentum= 0 ' /tmp/neiromantik_smoke/momres.txt || { echo "ПРОВАЛ: momentum не наследуется из best/meta"; cat /tmp/neiromantik_smoke/momres.txt; exit 1; }
	@grep -q 'momentum=0.000000' /tmp/neiromantik_smoke/mom0/meta.txt || { echo "ПРОВАЛ: meta не хранит momentum"; cat /tmp/neiromantik_smoke/mom0/meta.txt; exit 1; }
	@NEIROMANTIK_CLIP=0.01 ./ni models/neiromantik/train.nr /tmp/neiromantik_smoke/corpus.txt 2 /tmp/neiromantik_smoke/clip new 16 32 8 0.05 0.9 > /tmp/neiromantik_smoke/clip.txt 2>&1 || { echo "ПРОВАЛ: grad clip"; cat /tmp/neiromantik_smoke/clip.txt; exit 1; }
	@grep '^RESULT' /tmp/neiromantik_smoke/clip.txt | grep -q 'clip= 0.010000' || { echo "ПРОВАЛ: clip не применён"; cat /tmp/neiromantik_smoke/clip.txt; exit 1; }
	@grep '^RESULT' /tmp/neiromantik_smoke/clip.txt | grep -q 'lr= 0.027500' || { echo "ПРОВАЛ: LR-расписание (ожидался 0.027500)"; cat /tmp/neiromantik_smoke/clip.txt; exit 1; }
	@grep -q 'grad_clip=0.010000' /tmp/neiromantik_smoke/clip/meta.txt || { echo "ПРОВАЛ: clip нет в meta"; cat /tmp/neiromantik_smoke/clip/meta.txt; exit 1; }
	@if grep -Eiq '(^|[^a-z])(nan|inf)([^a-z]|$$)' /tmp/neiromantik_smoke/clip.txt; then echo "ПРОВАЛ: NaN/Inf при клиппинге"; cat /tmp/neiromantik_smoke/clip.txt; exit 1; fi
	@printf 'RESULT loss= nan\n' > /tmp/neiromantik_smoke/nan_probe.txt
	@grep -Eiq '(^|[^a-z])(nan|inf)([^a-z]|$$)' /tmp/neiromantik_smoke/nan_probe.txt || { echo "ПРОВАЛ: NaN-детектор не ловит nan (ложный зелёный)"; exit 1; }
	@rm -f /tmp/neiromantik_smoke/nan_probe.txt
	@echo "== neiromantik: снимки ckpt_<epoch> и ротация (NEIROMANTIK_SNAP/KEEP)"
	@rm -rf /tmp/neiromantik_smoke/snap
	@NEIROMANTIK_SNAP=2 NEIROMANTIK_KEEP=1 ./ni models/neiromantik/train.nr /tmp/neiromantik_smoke/corpus.txt 4 /tmp/neiromantik_smoke/snap new 16 32 8 > /tmp/neiromantik_smoke/snap.txt 2>&1 || { echo "ПРОВАЛ: nano snapshots"; cat /tmp/neiromantik_smoke/snap.txt; exit 1; }
	@test -d /tmp/neiromantik_smoke/snap/ckpt_4 || { echo "ПРОВАЛ: нет ckpt_4"; cat /tmp/neiromantik_smoke/snap.txt; exit 1; }
	@test ! -d /tmp/neiromantik_smoke/snap/ckpt_2 || { echo "ПРОВАЛ: ротация не удалила ckpt_2"; ls -d /tmp/neiromantik_smoke/snap/ckpt_*; exit 1; }
	@test -f /tmp/neiromantik_smoke/snap/best/meta.txt && test -f /tmp/neiromantik_smoke/snap/best/We.nrw || { echo "ПРОВАЛ: best/ не сохранён в цикле"; exit 1; }
	@./ni models/neiromantik/train.nr /tmp/neiromantik_smoke/corpus.txt 1 /tmp/neiromantik_smoke/snap/ckpt_4 resume > /tmp/neiromantik_smoke/snapresume.txt 2>&1 || { echo "ПРОВАЛ: resume из ckpt"; cat /tmp/neiromantik_smoke/snapresume.txt; exit 1; }
	@grep -q '^RESULT neiromantik' /tmp/neiromantik_smoke/snapresume.txt || { echo "ПРОВАЛ: ckpt resume нет RESULT"; cat /tmp/neiromantik_smoke/snapresume.txt; exit 1; }
	@echo "== neiromantik: новая линия метрик (NEIROMANTIK_METRIC_RESET)"
	@for mode in keep reset; do \
	  rm -rf /tmp/neiromantik_smoke/mreset_$$mode; \
	  cp -a /tmp/neiromantik_smoke/weights /tmp/neiromantik_smoke/mreset_$$mode; \
	  printf '0' > /tmp/neiromantik_smoke/mreset_$$mode/metric.txt; \
	done
	@./ni models/neiromantik/train.nr /tmp/neiromantik_smoke/corpus.txt 1 /tmp/neiromantik_smoke/mreset_keep resume > /tmp/neiromantik_smoke/mreset_keep.txt 2>&1 || { echo "ПРОВАЛ: metric keep"; cat /tmp/neiromantik_smoke/mreset_keep.txt; exit 1; }
	@grep -q 'prev metric= 0' /tmp/neiromantik_smoke/mreset_keep.txt || { echo "ПРОВАЛ: prev metric не прочитан"; cat /tmp/neiromantik_smoke/mreset_keep.txt; exit 1; }
	@grep -q 'not improved, keeping previous best' /tmp/neiromantik_smoke/mreset_keep.txt || { echo "ПРОВАЛ: без сброса метрика должна отвергаться"; cat /tmp/neiromantik_smoke/mreset_keep.txt; exit 1; }
	@test "$$(cat /tmp/neiromantik_smoke/mreset_keep/metric.txt)" = 0 || { echo "ПРОВАЛ: метрика перезаписана без сброса"; exit 1; }
	@NEIROMANTIK_METRIC_RESET=1 ./ni models/neiromantik/train.nr /tmp/neiromantik_smoke/corpus.txt 1 /tmp/neiromantik_smoke/mreset_reset resume > /tmp/neiromantik_smoke/mreset_reset.txt 2>&1 || { echo "ПРОВАЛ: metric reset"; cat /tmp/neiromantik_smoke/mreset_reset.txt; exit 1; }
	@grep -q 'metric reset: prev= 0' /tmp/neiromantik_smoke/mreset_reset.txt || { echo "ПРОВАЛ: metric reset не сработал"; cat /tmp/neiromantik_smoke/mreset_reset.txt; exit 1; }
	@grep -q 'saved ->' /tmp/neiromantik_smoke/mreset_reset.txt || { echo "ПРОВАЛ: веса новой линии не сохранены"; cat /tmp/neiromantik_smoke/mreset_reset.txt; exit 1; }
	@mt=$$(cat /tmp/neiromantik_smoke/mreset_reset/metric.txt); test "$$mt" != 0 && test "$$mt" = "$$(cat /tmp/neiromantik_smoke/mreset_reset/best/metric.txt)" || { echo "ПРОВАЛ: metric.txt/best не обновились ($$mt)"; exit 1; }
	@echo "== neiromantik: PROFILE (NEIROMANTIK_PROF=1)"
	@NEIROMANTIK_PROF=1 ./ni models/neiromantik/train.nr /tmp/neiromantik_smoke/corpus.txt 2 /tmp/neiromantik_smoke/prof new 32 64 16 > /tmp/neiromantik_smoke/prof.txt 2>&1 || { echo "ПРОВАЛ: nano prof"; cat /tmp/neiromantik_smoke/prof.txt; exit 1; }
	@grep -q '^PROFILE data= ' /tmp/neiromantik_smoke/prof.txt || { echo "ПРОВАЛ: нет PROFILE data="; cat /tmp/neiromantik_smoke/prof.txt; exit 1; }
	@grep -Eq '^PROFILE .*total= [0-9]+\.[0-9]+$$' /tmp/neiromantik_smoke/prof.txt || { echo "ПРОВАЛ: нет PROFILE total="; cat /tmp/neiromantik_smoke/prof.txt; exit 1; }
	@echo "== neiromantik: make info/gen/samples (переопределение путей)"
	@$(MAKE) --no-print-directory info NANO_OUT=/tmp/neiromantik_smoke/weights > /tmp/neiromantik_smoke/info.txt 2>&1 || { echo "ПРОВАЛ: make info"; cat /tmp/neiromantik_smoke/info.txt; exit 1; }
	@grep -q '^== neiromantik info ==' /tmp/neiromantik_smoke/info.txt || { echo "ПРОВАЛ: make info вывод"; cat /tmp/neiromantik_smoke/info.txt; exit 1; }
	@$(MAKE) --no-print-directory gen NANO_OUT=/tmp/neiromantik_smoke/weights NANO_PROMPT=a NANO_STEPS=8 > /tmp/neiromantik_smoke/gen2.txt 2>&1 || { echo "ПРОВАЛ: make gen"; cat /tmp/neiromantik_smoke/gen2.txt; exit 1; }
	@test -s /tmp/neiromantik_smoke/gen2.txt || { echo "ПРОВАЛ: make gen пустой вывод"; exit 1; }
	@$(MAKE) --no-print-directory samples NANO_OUT=/tmp/neiromantik_smoke/weights NANO_STEPS=8 NANO_SAMPLES='a|b' > /tmp/neiromantik_smoke/samples.txt 2>&1 || { echo "ПРОВАЛ: make samples"; cat /tmp/neiromantik_smoke/samples.txt; exit 1; }
	@grep -q '^samples: out=' /tmp/neiromantik_smoke/samples.txt || { echo "ПРОВАЛ: make samples заголовок"; cat /tmp/neiromantik_smoke/samples.txt; exit 1; }
	@[ "$$(grep -c '^--- prompt: ' /tmp/neiromantik_smoke/samples.txt)" = 2 ] || { echo "ПРОВАЛ: make samples не все промпты"; cat /tmp/neiromantik_smoke/samples.txt; exit 1; }
	@echo "== neiro v0.8: masked_crossentropy + autograd"
	@NEIRO_NCPU=1 ./ni tools/test_mce.nr > /tmp/neiro_mce_test.txt 2>&1 || { echo "ПРОВАЛ: masked_crossentropy"; cat /tmp/neiro_mce_test.txt; exit 1; }
	@grep -q 'MCE TEST OK' /tmp/neiro_mce_test.txt || { echo "ПРОВАЛ: masked_crossentropy (нет OK)"; cat /tmp/neiro_mce_test.txt; exit 1; }
	@rm -f /tmp/neiro_mce_test.txt
	@echo "== autograd: gradcheck relu/tanh"
	@NEIRO_NCPU=1 ./ni models/neiromantik/gradcheck.nr > /tmp/neiro_gradcheck_relu.txt 2>&1 || { echo "ПРОВАЛ: gradcheck relu"; cat /tmp/neiro_gradcheck_relu.txt; exit 1; }
	@grep -q 'GRADCHECK OK (relu)' /tmp/neiro_gradcheck_relu.txt || { echo "ПРОВАЛ: gradcheck relu (нет OK)"; cat /tmp/neiro_gradcheck_relu.txt; exit 1; }
	@NEIRO_NCPU=1 ./ni models/neiromantik/gradcheck.nr tanh > /tmp/neiro_gradcheck_tanh.txt 2>&1 || { echo "ПРОВАЛ: gradcheck tanh"; cat /tmp/neiro_gradcheck_tanh.txt; exit 1; }
	@grep -q 'GRADCHECK OK' /tmp/neiro_gradcheck_tanh.txt || { echo "ПРОВАЛ: gradcheck tanh (нет OK)"; cat /tmp/neiro_gradcheck_tanh.txt; exit 1; }
	@rm -f /tmp/neiro_gradcheck_relu.txt /tmp/neiro_gradcheck_tanh.txt
	@echo "== release: чистый архив (git-project, без promt/бэкапов/снапшотов)"
	@rm -rf kokan/weights/_release_test /tmp/neiro_release_test
	@mkdir -p /tmp/neiro_release_test kokan/weights
	@cp -a /tmp/neiromantik_smoke/weights_eval kokan/weights/_release_test
	@NEIRO_GIT_PROJECT=/tmp/neiro_release_test NEIRO_RELEASE_MODEL=kokan/weights/_release_test sh tools/archive.sh --release > /tmp/neiro_release_test/out.txt 2>&1 || { echo "ПРОВАЛ: archive --release"; cat /tmp/neiro_release_test/out.txt; rm -rf kokan/weights/_release_test; exit 1; }
	@ls /tmp/neiro_release_test/neiro_*._*/neiro_*._*.tar.gz >/dev/null 2>&1 || { echo "ПРОВАЛ: имя релиза neiro_<ver>._<ts>/neiro_<ver>._<ts>.tar.gz"; cat /tmp/neiro_release_test/out.txt; exit 1; }
	@ls /tmp/neiro_release_test/neiro_*._*/neiro_*._*.tar.gz.sha256 >/dev/null 2>&1 || { echo "ПРОВАЛ: нет .sha256 рядом с релизом"; exit 1; }
	@tar -tzf /tmp/neiro_release_test/neiro_*._*/neiro_*._*.tar.gz > /tmp/neiro_release_test/list.txt
	@for f in neiro/Makefile neiro/asm/p1_head.asm neiro/examples/xor.nr neiro/tools/archive.sh neiro/doc/spec.md neiro/models/neiromantik/train.nr neiro/kokan/weights/_release_test/best/We.nrw neiro/kokan/weights/_release_test/best/meta.txt; do \
	  grep -qx "$$f" /tmp/neiro_release_test/list.txt || { echo "ПРОВАЛ: в релизе нет $$f"; exit 1; }; done
	@for f in README.md start.md LICENSE NOTICE; do \
	  if [ -e "$$f" ]; then grep -qx "neiro/$$f" /tmp/neiro_release_test/list.txt || { echo "ПРОВАЛ: в релизе нет $$f"; exit 1; }; fi; done
	@if [ -d agent ]; then grep -q '^neiro/agent/' /tmp/neiro_release_test/list.txt || { echo "ПРОВАЛ: agent-заметки не попали в релиз"; exit 1; }; fi
	@if grep -Eq 'promt\.txt|dubli/|tochka_sborki/|\.o$$|kokan/20[0-9]{6}_|history\.txt' /tmp/neiro_release_test/list.txt; then \
	  echo "ПРОВАЛ: мусор в релизе"; grep -E 'promt\.txt|dubli/|tochka_sborki/|\.o$$|kokan/20[0-9]{6}_|history\.txt' /tmp/neiro_release_test/list.txt; exit 1; fi
	@rm -rf kokan/weights/_release_test /tmp/neiro_release_test
	@rm -rf /tmp/neiromantik_smoke
	@echo "== отдельная архитектурная ветка v2: генератор и BPE builder"
	@python3 tools/test_arch_v2.py || { echo "ПРОВАЛ: arch v2"; exit 1; }
	@echo "== подготовка русского корпуса v0.2-ru: синтаксис"
	@python3 -m py_compile tools/prep_ru_v02.py || { echo "ПРОВАЛ: prep_ru_v02"; exit 1; }
	@python3 -m py_compile tools/prep_arch_v2.py || { echo "ПРОВАЛ: prep_arch_v2"; exit 1; }
	@echo "== v0.2-ru: chunked long-window генератор train_v3"
	@python3 tools/gen_arch_v3.py --check || { echo "ПРОВАЛ: arch v3"; exit 1; }
	@echo "== честная оценка BPE-v3 без обучения (eval_v3)"
	@python3 tools/gen_eval_v3.py --check || { echo "ПРОВАЛ: eval v3"; exit 1; }
	@echo "== neiromantik-1: task-imprint генератор train_v4 и подготовка корпусов"
	@python3 -m py_compile tools/prep_task_bpe.py || { echo "ПРОВАЛ: prep_task_bpe"; exit 1; }
	@python3 tools/prep_task_bpe.py --spec 'dialog.core.txt:1' \
	  --lm-replay 2 --lm-replay-ids kokan/ru_v02/ids/ids.nrw \
	  --out-dir /tmp/opencode/task_prep_replay_test --W 128 > /dev/null
	@grep -q '"lm_replay_windows": 2' /tmp/opencode/task_prep_replay_test/meta.json || { echo "ПРОВАЛ: lm replay"; exit 1; }
	@python3 tools/gen_arch_v4.py --check || { echo "ПРОВАЛ: arch v4"; exit 1; }
	@echo "== v0.7.0.0: SGD effective LR + best optimizer snapshot"
	@python3 -c "import array,struct,pathlib; v=[4096+10,4096+20,4096+30,4096+2301]*3; p=pathlib.Path('/tmp/neiro_v4_efflr_ids.nrw'); p.write_bytes(b'NRW1'+struct.pack('<QQ',len(v),1)+array.array('d',v).tobytes())"
	@rm -rf /tmp/neiro_v4_efflr
	@NEIROMANTIK_LR_EFF=0.002 NEIRO_NCPU=1 ./ni models/neiromantik/train_v4.nr \
	  /tmp/neiro_v4_efflr_ids.nrw /tmp/neiro_v4_efflr_ids.nrw 2 \
	  /tmp/neiro_v4_efflr kokan/weights/neiromantik-v0.2-ru/best 4 0.02 0.9 \
	  > /tmp/neiro_v4_efflr.log 2>&1 || { echo "ПРОВАЛ: v4 eff lr"; cat /tmp/neiro_v4_efflr.log; exit 1; }
	@grep -q 'eff_lr= 0.002' /tmp/neiro_v4_efflr.log || { echo "ПРОВАЛ: eff_lr в логе"; cat /tmp/neiro_v4_efflr.log; exit 1; }
	@grep -q 'eff_lr=0.002' /tmp/neiro_v4_efflr/best/meta.txt || { echo "ПРОВАЛ: eff_lr в meta"; cat /tmp/neiro_v4_efflr/best/meta.txt; exit 1; }
	@test -s /tmp/neiro_v4_efflr/best/VWe.nrw || { echo "ПРОВАЛ: best без momentum-буфера"; exit 1; }
	@rm -rf /tmp/neiro_v4_trainonly
	@NEIROMANTIK_TRAIN_ONLY=Wh NEIRO_NCPU=1 ./ni models/neiromantik/train_v4.nr \
	  /tmp/neiro_v4_efflr_ids.nrw /tmp/neiro_v4_efflr_ids.nrw 2 \
	  /tmp/neiro_v4_trainonly kokan/weights/neiromantik-v0.2-ru/best 4 0.01 0.9 \
	  > /tmp/neiro_v4_trainonly.log 2>&1 || { echo "ПРОВАЛ: v4 train-only"; cat /tmp/neiro_v4_trainonly.log; exit 1; }
	@grep -q 'train_only=Wh' /tmp/neiro_v4_trainonly/best/meta.txt || { echo "ПРОВАЛ: train_only в meta"; exit 1; }
	@rm -rf /tmp/neiro_v4_resume
	@NEIRO_NCPU=1 ./ni models/neiromantik/train_v4.nr \
	  /tmp/neiro_v4_efflr_ids.nrw /tmp/neiro_v4_efflr_ids.nrw 2 \
	  /tmp/neiro_v4_resume kokan/weights/neiromantik-v0.2-ru/best 4 0.01 0.9 \
	  > /tmp/neiro_v4_resume1.log 2>&1 || { echo "ПРОВАЛ: v4 resume stage 1"; cat /tmp/neiro_v4_resume1.log; exit 1; }
	@NEIROMANTIK_RESUME=1 NEIRO_NCPU=1 ./ni models/neiromantik/train_v4.nr \
	  /tmp/neiro_v4_efflr_ids.nrw /tmp/neiro_v4_efflr_ids.nrw 4 \
	  /tmp/neiro_v4_resume2 /tmp/neiro_v4_resume/best 4 0.01 0.9 \
	  > /tmp/neiro_v4_resume2.log 2>&1 || { echo "ПРОВАЛ: v4 resume stage 2"; cat /tmp/neiro_v4_resume2.log; exit 1; }
	@grep -q 'resume= 2' /tmp/neiro_v4_resume2.log || { echo "ПРОВАЛ: resume не прочитан"; cat /tmp/neiro_v4_resume2.log; exit 1; }
	@grep -q 'resume=2' /tmp/neiro_v4_resume2/best/meta.txt || { echo "ПРОВАЛ: resume в meta"; cat /tmp/neiro_v4_resume2/best/meta.txt; exit 1; }
	@echo "== v0.7.0.2: best сбрасывается при каждом новом минимуме val_loss"
	@grep -q 'V4 best -> ' /tmp/neiro_v4_efflr.log || { echo "ПРОВАЛ: нет сброса best во время обучения"; cat /tmp/neiro_v4_efflr.log; exit 1; }
	@grep -q 'best_epoch=' /tmp/neiro_v4_efflr/best/meta.txt || { echo "ПРОВАЛ: best_epoch в meta"; cat /tmp/neiro_v4_efflr/best/meta.txt; exit 1; }
	@rm -rf /tmp/neiro_resume_epoch; mkdir -p /tmp/neiro_resume_epoch/epoch_7
	@printf 'name=x\\nepoch=7\\n' > /tmp/neiro_resume_epoch/epoch_7/meta.txt
	@tools/train_v4_resume.sh /tmp/neiro_resume_epoch /tmp/neiro_v4_efflr_ids.nrw \
	  /tmp/neiro_v4_efflr_ids.nrw 7 > /tmp/neiro_resume_epoch.log 2>&1 || { cat /tmp/neiro_resume_epoch.log; exit 1; }
	@grep -q 'уже пройдено epoch=7' /tmp/neiro_resume_epoch.log || { echo "ПРОВАЛ: resume из epoch_N"; cat /tmp/neiro_resume_epoch.log; exit 1; }
	@echo "== neiromantik-1: BPE tool-ветка перевода generate_v3"
	@python3 tools/gen_arch_v5.py --check || { echo "ПРОВАЛ: arch v5"; exit 1; }
	@out=$$(./ni models/neiromantik/generate_v3.nr /tmp/neiro_v5_no_weights \
	  "Переведи на английский: Привет!" 32 0 0 0 -1 0 8 1); \
	  case "$$out" in *"Hello!"*) ;; *) echo "ПРОВАЛ: enru tool"; exit 1;; esac
	@echo "== generate_auto: tool-прелюдия для BPE-чекпоинтов"
	@bash -n tools/generate_auto.sh || { echo "ПРОВАЛ: generate_auto"; exit 1; }
	@python3 tools/gen_tool_try.py --check || { echo "ПРОВАЛ: tool_try"; exit 1; }
	@out=$$(./ni tools/tool_try.nr dummy "gcd(12,18)=" 8 0 0 0 -1 0 8 1 1); \
	  case "$$out" in *"6"*) ;; *) echo "ПРОВАЛ: tool_try gcd"; exit 1;; esac
	@echo "== шаги скармливания книг: prep_book_stream + feed_book"
	@python3 -m py_compile tools/prep_book_stream.py tools/test_book_stream.py tools/check_book_stream.py || { echo "ПРОВАЛ: prep_book_stream"; exit 1; }
	@bash -n tools/feed_book.sh || { echo "ПРОВАЛ: feed_book"; exit 1; }
	@python3 tools/test_book_stream.py || { echo "ПРОВАЛ: book stream"; exit 1; }
	@python3 tools/check_book_stream.py || { echo "ПРОВАЛ: book stream check"; exit 1; }
	@python3 -m py_compile tools/diagnose_pairs_bpe.py tools/test_pair_diag.py || { echo "ПРОВАЛ: pair diag compile"; exit 1; }
	@python3 tools/test_pair_diag.py || { echo "ПРОВАЛ: pair diag"; exit 1; }
	@echo "== v0.7.0.5: longctx gate (dry-run, точное число BPE-токенов)"
	@python3 -m py_compile tools/longctx_eval.py || { echo "ПРОВАЛ: longctx compile"; exit 1; }
	@python3 tools/longctx_eval.py kokan/weights/neiromantik-1/best \
	  --distances 0,4,8 --dry-run > /tmp/neiro_longctx_dry.$$.out 2>&1 \
	  || { cat /tmp/neiro_longctx_dry.$$.out; exit 1; }
	@grep -q '^LONGCTX_DRY distance=4 prompt_tokens=17 ' /tmp/neiro_longctx_dry.$$.out \
	  || { cat /tmp/neiro_longctx_dry.$$.out; rm -f /tmp/neiro_longctx_dry.$$.out; exit 1; }
	@rm -f /tmp/neiro_longctx_dry.$$.out
	@echo "== книга по частям для T=61440: train_v3b + feed_book_v3"
	@bash -n tools/feed_book_v3.sh || { echo "ПРОВАЛ: feed_book_v3"; exit 1; }
	@python3 tools/gen_arch_v3.py --fixed-vocab --out models/neiromantik/train_v3b.nr --check || { echo "ПРОВАЛ: arch v3b"; exit 1; }
	@echo "== шардированное обучение: train_v3s + train_par (один процесс на P-ядро)"
	@python3 tools/gen_arch_v3.py --shard --out models/neiromantik/train_v3s.nr --check || { echo "ПРОВАЛ: arch v3s"; exit 1; }
	@echo "== задел T=245760 (режим A): train_v3t + train_v3ts"
	@python3 tools/gen_arch_v3.py --t245760 --out models/neiromantik/train_v3t.nr --check || { echo "ПРОВАЛ: arch v3t"; exit 1; }
	@python3 tools/gen_arch_v3.py --t245760 --shard --out models/neiromantik/train_v3ts.nr --check || { echo "ПРОВАЛ: arch v3ts"; exit 1; }
	@bash -n tools/train_par.sh || { echo "ПРОВАЛ: train_par"; exit 1; }
	@python3 -m py_compile tools/soup_weights.py || { echo "ПРОВАЛ: soup_weights"; exit 1; }
	@bash -n tools/bench_gpu_vs_p.sh || { echo "ПРОВАЛ: bench_gpu_vs_p"; exit 1; }
	@echo "== v0.7.0.1: GC root hash (O(1) mark_root)"
	@NEIRO_NCPU=1 ./ni examples/gc_hash_v0701.nr > /tmp/neiro_gc_hash.$$.out || { echo "ПРОВАЛ: gc hash"; cat /tmp/neiro_gc_hash.$$.out; exit 1; }
	@grep -q '^GC HASH OK$$' /tmp/neiro_gc_hash.$$.out || { echo "ПРОВАЛ: нет GC HASH OK"; cat /tmp/neiro_gc_hash.$$.out; exit 1; }
	@rm -f /tmp/neiro_gc_hash.$$.out

	@echo "== test OK"

test-arch-v2:
	@python3 tools/test_arch_v2.py

# Воспроизводимый замер стоимости gc() с большим числом живых корней (v0.7.0.1).
bench-gc: ni
	@echo "== v0.7.0.1: gc() с 400 живыми блоками, 20 вызовов"
	@NEIRO_NCPU=1 ./ni examples/gc_hash_v0701.nr | grep -E 'GCHASH gc20=|GC HASH OK'

# Замер GPU-моста на реальных формах chanked-attention (f32, порт 19781).
bench-gpu-v3: ni gpu-daemon gpu-client
	@echo "== GPU-мост на формах train_v3 (W=4096, D=256), порт 19781"
	@mkdir -p /tmp/opencode
	@rm -f /tmp/opencode/gpu_v3_daemon.log /tmp/opencode/gpu_v3.pid
	@(./tochka_sborki/gpu_matmul_daemon 19781 f32 > /tmp/opencode/gpu_v3_daemon.log 2>&1 & echo $$! > /tmp/opencode/gpu_v3.pid)
	@trap 'kill $$(cat /tmp/opencode/gpu_v3.pid) 2>/dev/null || true' EXIT INT TERM; \
	  sleep 1; \
	  NEIRO_GPU_PORT=19781 NEIRO_NCPU=1 ./ni tools/gpu_bench_v3.nr

# Сравнение GPU-моста с честным 8-поточным P-пулом (демон на E-ядре).
bench-gpu-vs-p: ni gpu-daemon gpu-client
	@echo "== GPU-мост против 8 P-ядер (порт 19781)"
	@chmod +x tools/bench_gpu_vs_p.sh
	@tools/bench_gpu_vs_p.sh 19781

# Полный smoke «книга по частям» для длиннооконной линии (2 шага, ~2 мин).
test-book-v3: ni
	@echo "== книжные шаги для T=61440 (2 куска, E-ядра)"
	@rm -rf /tmp/opencode/book_v3_test /tmp/opencode/book_v3_stream
	@python3 tools/prep_book_stream.py --book kokan/data.clean.txt --book-id smoke \
	  --out-dir /tmp/opencode/book_v3_stream --part-chars 32768 --overlap-chars 128
	@env BASE=kokan/weights/neiromantik-v0.2-ru/best STREAM_DIR=/tmp/opencode/book_v3_stream \
	  NEIRO_NCPU=1 EPOCHS=1 MAX_STEPS=2 BOOK_V=2304 taskset -c 16-27 \
	  tools/feed_book_v3.sh /tmp/opencode/book_v3_test
	@test "$$(cat /tmp/opencode/book_v3_test/cursor.txt)" = "2"
	@test -f /tmp/opencode/book_v3_test/checkpoint/We.nrw
	@echo "TEST BOOK V3 OK"

test-algo: ni
	@echo "== algorithm lab: флаги улучшения обучения"
	@rm -rf /tmp/neiro_algo_smoke
	@mkdir -p /tmp/neiro_algo_smoke
	@i=0; while [ $$i -lt 24 ]; do printf 'Привет мир hello neiro lab. ababab 0123456789\n'; i=$$((i+1)); done > /tmp/neiro_algo_smoke/corpus.txt
	@NEIRO_NCPU=2 ./ni models/neiromantik/train_lab.nr /tmp/neiro_algo_smoke/corpus.txt 5 /tmp/neiro_algo_smoke/base new 16 32 16 > /tmp/neiro_algo_smoke/base.log 2>&1 || { echo "ПРОВАЛ: lab default"; cat /tmp/neiro_algo_smoke/base.log; exit 1; }
	@NEIRO_NCPU=2 ./ni models/neiromantik/train.nr /tmp/neiro_algo_smoke/corpus.txt 5 /tmp/neiro_algo_smoke/ref new 16 32 16 > /tmp/neiro_algo_smoke/ref.log 2>&1 || { echo "ПРОВАЛ: train.nr ref"; cat /tmp/neiro_algo_smoke/ref.log; exit 1; }
	@b=$$(cat /tmp/neiro_algo_smoke/base/best/metric.txt); r=$$(cat /tmp/neiro_algo_smoke/ref/best/metric.txt); \
	  [ "$$b" = "$$r" ] || { echo "ПРОВАЛ: lab default != train.nr ($$b != $$r)"; exit 1; }
	@grep -q 'LAB: seed= 1337  ls= 0  accum= 1  adamw= 0  tie= 0' /tmp/neiro_algo_smoke/base.log || { echo "ПРОВАЛ: LAB line"; cat /tmp/neiro_algo_smoke/base.log; exit 1; }
	@for spec in "ls:NEIROMANTIK_LS=0.05" "accum:NEIROMANTIK_ACCUM=4" "tie:NEIROMANTIK_TIE=1" "cos:NEIROMANTIK_SCHED=cosine NEIROMANTIK_WARMUP=2"; do \
	  n=$${spec%%:*}; e=$${spec#*:}; \
	  env $$e NEIRO_NCPU=2 ./ni models/neiromantik/train_lab.nr /tmp/neiro_algo_smoke/corpus.txt 5 /tmp/neiro_algo_smoke/$$n new 16 32 16 > /tmp/neiro_algo_smoke/$$n.log 2>&1 || { echo "ПРОВАЛ: $$n"; cat /tmp/neiro_algo_smoke/$$n.log; exit 1; }; \
	  grep -q '^BEST neiromantik' /tmp/neiro_algo_smoke/$$n.log || { echo "ПРОВАЛ: $$n без BEST"; exit 1; }; \
	  if grep -Ewq 'nan|inf' /tmp/neiro_algo_smoke/$$n.log; then echo "ПРОВАЛ: $$n nan/inf"; exit 1; fi; \
	done
	@env NEIROMANTIK_OPT=adamw NEIROMANTIK_ACCUM=4 NEIROMANTIK_ETA=0.005 NEIRO_NCPU=2 ./ni models/neiromantik/train_lab.nr /tmp/neiro_algo_smoke/corpus.txt 5 /tmp/neiro_algo_smoke/adamw new 16 32 16 > /tmp/neiro_algo_smoke/adamw.log 2>&1 || { echo "ПРОВАЛ: adamw"; cat /tmp/neiro_algo_smoke/adamw.log; exit 1; }
	@grep -q '^BEST neiromantik' /tmp/neiro_algo_smoke/adamw.log || { echo "ПРОВАЛ: adamw без BEST"; cat /tmp/neiro_algo_smoke/adamw.log; exit 1; }
	@if grep -Ewq 'nan|inf' /tmp/neiro_algo_smoke/adamw.log; then echo "ПРОВАЛ: adamw nan/inf"; cat /tmp/neiro_algo_smoke/adamw.log; exit 1; fi
	@test -f /tmp/neiro_algo_smoke/adamw/best/SWe.nrw && grep -q 'opt_step=' /tmp/neiro_algo_smoke/adamw/best/meta.txt || { echo "ПРОВАЛ: adamw состояние не сохранено"; exit 1; }
	@env NEIROMANTIK_OPT=adamw NEIROMANTIK_ACCUM=4 NEIROMANTIK_ETA=0.005 NEIRO_NCPU=2 ./ni models/neiromantik/train_lab.nr /tmp/neiro_algo_smoke/corpus.txt 2 /tmp/neiro_algo_smoke/adamw best > /tmp/neiro_algo_smoke/resume.log 2>&1 || { echo "ПРОВАЛ: adamw resume"; cat /tmp/neiro_algo_smoke/resume.log; exit 1; }
	@grep -q 'loaded adamw state' /tmp/neiro_algo_smoke/resume.log || { echo "ПРОВАЛ: adamw resume не загрузил S*"; cat /tmp/neiro_algo_smoke/resume.log; exit 1; }
	@rm -rf /tmp/neiro_algo_smoke/soup_alpha
	@python3 tools/soup_weights.py --alpha 0.7 /tmp/neiro_algo_smoke/soup_alpha \
	  /tmp/neiro_algo_smoke/base/best /tmp/neiro_algo_smoke/adamw/best > /dev/null
	@grep -q '^method=interp-0.70$$' /tmp/neiro_algo_smoke/soup_alpha/meta.txt || { echo "ПРОВАЛ: soup --alpha"; exit 1; }
	@echo "== v0.7.0.0: автономный раннер (resume-маркеры, dry-run, отказ)"
	@bash -n tools/autonomous_runner.sh || { echo "ПРОВАЛ: autonomous_runner syntax"; exit 1; }
	@rm -rf /tmp/neiro_autonomous_test; mkdir -p /tmp/neiro_autonomous_test
	@printf 'dry|true||60|0\n' > /tmp/neiro_autonomous_test/plan.txt
	@tools/autonomous_runner.sh --plan /tmp/neiro_autonomous_test/plan.txt \
	  --run-dir /tmp/neiro_autonomous_test/run --dry-run \
	  > /tmp/neiro_autonomous_test/dry.log 2>&1 || { cat /tmp/neiro_autonomous_test/dry.log; exit 1; }
	@test -f /tmp/neiro_autonomous_test/run/ALL_STAGES_DONE || { echo "ПРОВАЛ: autos runner done"; exit 1; }
	@printf 'bad|false||60|0\n' > /tmp/neiro_autonomous_test/plan_bad.txt
	@if tools/autonomous_runner.sh --plan /tmp/neiro_autonomous_test/plan_bad.txt \
	  --run-dir /tmp/neiro_autonomous_test/run_bad > /dev/null 2>&1; then \
	  echo "ПРОВАЛ: autos runner не заметил отказ"; exit 1; fi
	@grep -q 'FAIL rc=1' /tmp/neiro_autonomous_test/run_bad/status.md || { echo "ПРОВАЛ: autos runner status"; exit 1; }
	@printf 'mark|touch "$$RUN_DIR/mark.done"|$$RUN_DIR/mark.done|60|0\n' > /tmp/neiro_autonomous_test/plan_mark.txt
	@tools/autonomous_runner.sh --plan /tmp/neiro_autonomous_test/plan_mark.txt \
	  --run-dir /tmp/neiro_autonomous_test/run > /tmp/neiro_autonomous_test/mark.log 2>&1 || { cat /tmp/neiro_autonomous_test/mark.log; exit 1; }
	@test -f /tmp/neiro_autonomous_test/run/mark.done || { echo "ПРОВАЛ: маркер $$RUN_DIR не раскрыт"; exit 1; }
	@grep -q '| mark | OK |' /tmp/neiro_autonomous_test/run/status.md || { echo "ПРОВАЛ: autos runner marker status"; exit 1; }
	@bash -n tools/train_v4_resume.sh || { echo "ПРОВАЛ: train_v4_resume syntax"; exit 1; }
	@rm -rf /tmp/neiro_resume_done; mkdir -p /tmp/neiro_resume_done/best
	@printf 'name=x\\nbest_epoch=4\\n' > /tmp/neiro_resume_done/best/meta.txt
	@tools/train_v4_resume.sh /tmp/neiro_resume_done /tmp/neiro_v4_efflr_ids.nrw \
	  /tmp/neiro_v4_efflr_ids.nrw 4 > /tmp/neiro_resume_done.log 2>&1 || { cat /tmp/neiro_resume_done.log; exit 1; }
	@grep -q 'пройдено epoch=4' /tmp/neiro_resume_done.log || { echo "ПРОВАЛ: resume guard"; cat /tmp/neiro_resume_done.log; exit 1; }
	@echo "== pair-diag: честная диагностика 0/N gates"
	@taskset -c 1 env NEIRO_NCPU=1 python3 tools/diagnose_pairs_bpe.py \
	  kokan/weights/neiromantik-1/best models/neiromantik/dialog.core.txt \
	  kokan/ru_v02/ids/merges.txt 64 --limit 1 \
	  > /tmp/neiro_pair_diag.log 2>&1 || { cat /tmp/neiro_pair_diag.log; exit 1; }
	@grep -q '^PAIR_DIAG .* exact=1' /tmp/neiro_pair_diag.log || { cat /tmp/neiro_pair_diag.log; exit 1; }
	@bash -n tools/eval_nano1.sh || { echo "ПРОВАЛ: eval_nano1 syntax"; exit 1; }
	@grep -q 'NANO1_DIAG start' tools/eval_nano1.sh || { echo "ПРОВАЛ: eval_nano1 diagnostics"; exit 1; }
	@echo "== v0.7.0.2: честный gates-скрининг всех чекпоинтов длинного прогона"
	@python3 -m py_compile tools/pair_eval_bpe.py tools/sweep_checkpoints.py \
	  tools/prep_task_bpe.py tools/test_prep_replay.py tools/test_eval_gate_files.py \
	  tools/gates_candidate.py tools/test_gates_candidate.py \
	  tools/prep_longctx_bpe.py tools/test_prep_longctx.py \
	  tools/longctx_eval.py tools/test_longctx_gate.py \
	  tools/gate_report.py tools/release_check.py tools/test_release_process.py \
	  || { echo "ПРОВАЛ: checkpoint sweep compile"; exit 1; }
	@python3 tools/test_eval_gate_files.py \
	  || { echo "ПРОВАЛ: eval gate file names"; exit 1; }
	@taskset -c 1 env NEIRO_NCPU=1 python3 tools/test_gates_candidate.py \
	  || { echo "ПРОВАЛ: gates candidate selection"; exit 1; }
	@taskset -c 1 env NEIRO_NCPU=1 python3 tools/test_longctx_gate.py \
	  || { echo "ПРОВАЛ: long-context gate"; exit 1; }
	@taskset -c 1 env NEIRO_NCPU=1 python3 tools/test_prep_longctx.py \
	  || { echo "ПРОВАЛ: long-context curriculum prep"; exit 1; }
	@taskset -c 1 env NEIRO_NCPU=1 python3 tools/test_release_process.py \
	  || { echo "ПРОВАЛ: release process"; exit 1; }
	@taskset -c 1 env NEIRO_NCPU=1 python3 tools/test_prep_replay.py \
	  || { echo "ПРОВАЛ: interleaved LM replay"; exit 1; }
	@if python3 tools/pair_eval_bpe.py /tmp/neiro_no_such_model \
	  models/neiromantik/dialog.core.txt kokan/ru_v02/ids/merges.txt 1 \
	  > /tmp/neiro_no_model.log 2>&1; then \
	  echo "ПРОВАЛ: отсутствующая модель не вызвала ошибку"; exit 1; fi
	@grep -q 'PAIR_EVAL_BPE ERROR' /tmp/neiro_no_model.log \
	  || { cat /tmp/neiro_no_model.log; exit 1; }
	@python3 -c 'import sys; sys.path.insert(0, "tools"); \
	  from sweep_checkpoints import VAL_RE; \
	  m = VAL_RE.search("val_loss= 6.110973  ppl= 450.777270"); \
	  assert m and m.group(1) == "6.110973", m; print("SWEEP VAL OK")' \
	  || { echo "ПРОВАЛ: sweep val_loss regex"; exit 1; }
	@rm -rf /tmp/neiro_sweep_test; mkdir -p /tmp/neiro_sweep_test/ckpts
	@ln -s "$(CURDIR)/kokan/weights/neiromantik-1/best" /tmp/neiro_sweep_test/ckpts/best
	@ln -s "$(CURDIR)/kokan/weights/neiromantik-1/best" /tmp/neiro_sweep_test/ckpts/epoch_1
	@taskset -c 1 env NEIRO_NCPU=1 python3 tools/sweep_checkpoints.py \
	  --root /tmp/neiro_sweep_test/ckpts --out /tmp/neiro_sweep_test/gates.tsv \
	  --checkpoints best,epoch_1 --limit 1 --no-tool --no-lm-val \
	  > /tmp/neiro_sweep_test/log 2>&1 \
	  || { cat /tmp/neiro_sweep_test/log; exit 1; }
	@awk -F '\t' '$$1=="best" && $$2=="1/1" && $$3=="1/1" && $$4=="1/1" \
	  { ok=1 } END { exit !ok }' /tmp/neiro_sweep_test/gates.tsv \
	  || { cat /tmp/neiro_sweep_test/gates.tsv; exit 1; }
	@taskset -c 1 env NEIRO_NCPU=1 python3 tools/sweep_checkpoints.py \
	  --root /tmp/neiro_sweep_test/ckpts --out /tmp/neiro_sweep_test/gates.tsv \
	  --checkpoints best,epoch_1 --limit 1 --no-tool --no-lm-val \
	  > /tmp/neiro_sweep_test/resume.log 2>&1 || { cat /tmp/neiro_sweep_test/resume.log; exit 1; }
	@grep -q 'SKIP best' /tmp/neiro_sweep_test/resume.log \
	  || { cat /tmp/neiro_sweep_test/resume.log; exit 1; }
	@python3 -m py_compile tools/check_book_stream.py tools/prep_classic_stream.py tools/test_prep_classic_stream.py tools/prep_classic_dialogue.py tools/test_prep_classic_dialogue.py tools/prep_mom_stream.py tools/test_prep_mom_stream.py tools/check_values_probe.py \
	  || { echo "ПРОВАЛ: stream compile"; exit 1; }
	@python3 tools/check_book_stream.py \
	  || { echo "ПРОВАЛ: book stream check"; exit 1; }
	@python3 tools/test_prep_classic_stream.py \
	  || { echo "ПРОВАЛ: classic stream"; exit 1; }
	@python3 tools/test_prep_classic_dialogue.py \
	  || { echo "ПРОВАЛ: classic dialogue"; exit 1; }
	@python3 tools/test_prep_mom_stream.py \
	  || { echo "ПРОВАЛ: mom stream"; exit 1; }
	@python3 tools/check_values_probe.py \
	  || { echo "ПРОВАЛ: values probe"; exit 1; }
	@echo "== test-algo OK"

diag-pairs: ni
	@python3 tools/diagnose_pairs_bpe.py \
	  "$(DIAG_MODEL)" "$(DIAG_CORPUS)" kokan/ru_v02/ids/merges.txt 128 \
	  --limit "$(DIAG_LIMIT)" --offset "$(DIAG_OFFSET)"

# Честный long-context gate; тяжёлый контур не трогаем — только SMT-ядро.
longctx: ni
	@taskset -c 1 env NEIRO_NCPU=1 python3 tools/longctx_eval.py \
	  "$(LONGCTX_MODEL)" --distances "$(LONGCTX_DIST)" --out "$(LONGCTX_OUT)"

# Единый отчёт по gates и проверка готовности публичного релиза.
# Не промотирует веса и не делает push: только честный verdict + причины FAIL.
gate-report:
	@taskset -c 1 env NEIRO_NCPU=1 python3 tools/gate_report.py \
	  --gates "$(GATES_LOG)" --sweep "$(SWEEP_TSV)" --longctx "$(LONGCTX_TSV)" \
	  --version "$(RELEASE_VERSION)" \
	  --out-json /tmp/opencode/gate_report.json --out-md /tmp/opencode/gate_report.md

release-check:
	@taskset -c 1 env NEIRO_NCPU=1 python3 tools/release_check.py \
	  --gates "$(GATES_LOG)" --sweep "$(SWEEP_TSV)" --longctx "$(LONGCTX_TSV)" \
	  --expect-version "$(RELEASE_VERSION)"

clean:
	rm -f asm/ni.o asm/ni.asm ni

docs-check: ni
	./ni tools/check_docs.nr

docs-hook:
	cp tools/git_pre_commit.sh .git/hooks/pre-commit
	chmod +x .git/hooks/pre-commit
	@echo "docs-hook установлен: .git/hooks/pre-commit -> tools/git_pre_commit.sh"

.PHONY: test test-gpu test-algo diag-pairs longctx gate-report release-check self clean hw profile prof runs data-clean gpu gpu-matmul gpu-daemon gpu-client mathbench mathgen release model-merge model-freeze model-verify model-check docs-check docs-hook
