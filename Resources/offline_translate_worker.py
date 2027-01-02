#!/usr/bin/env python3
"""
Kerno 100% Offline Neural Translator Worker (51 languages on Apple Silicon, 11 on Intel).
Prefers Google DeepMind TranslateGemma-4B-IT (4-bit Apple Silicon MLX) with
<end_of_turn> EOS stopping and per-language-pair KV prefix caching (~140–380ms
per translation on Apple Silicon GPU). Falls back to legacy CTranslate2 Argos
pair models if MLX/TranslateGemma is not installed.
Zero network access at runtime.
"""
import json
import os
import re
import signal
import sys
import threading
import unicodedata

# Enforce strictly offline execution at the HuggingFace / Transformers library level
os.environ["HF_HUB_OFFLINE"] = "1"
os.environ["TRANSFORMERS_OFFLINE"] = "1"
os.environ["TOKENIZERS_PARALLELISM"] = "false"


# The model drops sentences when it gets much more text than this at once.
MAX_CHUNK_CHARS = 1000
# One Chinese, Japanese or Korean character carries about as much as three letters.
MAX_DENSE_CHUNK_CHARS = 350

# Codes and names exactly as in the chat template of the model.
LANG_NAMES = {
    "ru": "Russian",
    "en": "English",
    "ro": "Romanian",
    "de": "German",
    "es": "Spanish",
    "fr": "French",
    "pt-BR": "Portuguese",
    "zh-Hans": "Chinese",
    "ja": "Japanese",
    "ko": "Korean",
    "hi": "Hindi",
    # Only TranslateGemma knows the languages below; there are no pair models for them here.
    "it": "Italian",
    "nl": "Dutch",
    "pl": "Polish",
    "uk": "Ukrainian",
    "cs": "Czech",
    "sk": "Slovak",
    "sl": "Slovenian",
    "hr": "Croatian",
    "sr": "Serbian",
    "bg": "Bulgarian",
    "el": "Greek",
    "hu": "Hungarian",
    "sv": "Swedish",
    "da": "Danish",
    "no": "Norwegian",
    "fi": "Finnish",
    "is": "Icelandic",
    "et": "Estonian",
    "lv": "Latvian",
    "lt": "Lithuanian",
    "ca": "Catalan",
    "tr": "Turkish",
    "ar": "Arabic",
    "he": "Hebrew",
    "fa": "Persian",
    "ur": "Urdu",
    "bn": "Bengali",
    "mr": "Marathi",
    "gu": "Gujarati",
    "pa": "Punjabi",
    "ta": "Tamil",
    "te": "Telugu",
    "kn": "Kannada",
    "ml": "Malayalam",
    "th": "Thai",
    "vi": "Vietnamese",
    "id": "Indonesian",
    "fil-PH": "Filipino",
    "sw": "Swahili",
    "zu": "Zulu",
}
SUPPORTED_LANGS = set(LANG_NAMES)
DENSE_LANGS = {"zh-Hans", "ja", "ko"}
# Sentences follow each other without a space.
UNSPACED_LANGS = {"zh-Hans", "ja"}

# In rarer languages the model sometimes slips into another alphabet in the middle of a word,
# so for these it gets only the letters of the language, Latin and Greek ones (names, units)
# and foreign words from the source; words in the source language itself have to be translated.
WIDELY_SPOKEN = {"ru", "en", "ro", "de", "es", "fr", "pt-BR", "zh-Hans", "ja", "ko", "hi"}
OWN_SCRIPT = {
    "uk": "CYRILLIC", "bg": "CYRILLIC", "sr": "CYRILLIC", "he": "HEBREW",
    "ar": "ARABIC", "fa": "ARABIC", "ur": "ARABIC", "mr": "DEVANAGARI", "bn": "BENGALI", "gu": "GUJARATI",
    "ta": "TAMIL", "te": "TELUGU", "kn": "KANNADA", "ml": "MALAYALAM", "th": "THAI",
}
SOURCE_SCRIPTS = {
    **{code: {script} for code, script in OWN_SCRIPT.items()}, "ru": {"CYRILLIC"}, "hi": {"DEVANAGARI"}, "pa": {"GURMUKHI"},
    "zh-Hans": {"CJK"}, "ja": {"CJK", "HIRAGANA", "KATAKANA"}, "ko": {"HANGUL", "CJK"},
}
OTHER_SCRIPTS = set.union(*SOURCE_SCRIPTS.values()) | {
    "ORIYA", "SINHALA", "TIBETAN", "LAO", "MYANMAR", "KHMER", "ARMENIAN", "GEORGIAN", "ETHIOPIC",
    "SYRIAC", "THAANA", "MONGOLIAN", "CHEROKEE", "CANADIAN", "BOPOMOFO",
}
# One word or phrase over and over: the model is stuck.
STUCK = re.compile(r"(\S{2,}|\S.{2,60}?\S)(?:\s+\1){3,}", re.DOTALL)


def scripts_of(text: str) -> set:
    """Alphabets of the text except Latin and Greek, by the Unicode names of its letters and vowel signs."""
    names = (unicodedata.name(char, "").split(" ")[0] for char in set(text) if unicodedata.category(char)[0] in "LM")
    return OTHER_SCRIPTS.intersection(names)


def is_stuck(output: str, source: str) -> bool:
    return bool(STUCK.search(output)) and not STUCK.search(source)


def split_by_length(sentence: str, limit: int):
    """Cut a single endless sentence at spaces, or anywhere if it has none."""
    pieces = []
    rest = sentence
    while len(rest) > limit:
        cut = rest.rfind(" ", limit // 2, limit)
        if cut < 0:
            cut = limit
        pieces.append(rest[:cut].strip())
        rest = rest[cut:].strip()
    if rest:
        pieces.append(rest)
    return pieces


def split_for_model(text: str, limit: int = MAX_CHUNK_CHARS):
    """Split into (chunk, separator) pairs: by paragraphs, then lines, then sentences.

    Joining chunk + separator keeps every line break of the original text.
    """
    result = []

    def add(piece: str, separator: str):
        # Neighbours that fit together stay together, so the model sees more context.
        if result:
            chunk, between = result[-1]
            if "\n\n" not in between and len(chunk) + len(between) + len(piece) <= limit:
                result[-1] = (chunk + between + piece, separator)
                return
        result.append((piece, separator))

    parts = re.split(r"(\n\s*\n)", text)
    for index in range(0, len(parts), 2):
        gap = parts[index + 1] if index + 1 < len(parts) else ""
        if gap:
            gap = "\n" * max(2, gap.count("\n"))
        lines = parts[index].split("\n")
        for number, line in enumerate(lines):
            after = "\n" if number + 1 < len(lines) else gap
            if len(line) <= limit:
                add(line, after)
                continue
            pieces = []
            for sentence in split_sentences_smart(line):
                pieces.extend(split_by_length(sentence, limit))
            for position, piece in enumerate(pieces):
                between = "" if piece[-1] in "。！？" else " "
                add(piece, between if position + 1 < len(pieces) else after)
    return result


def sentence_gap(gap: str, dst: str) -> str:
    """The separator between two sentences in the target language; line breaks stay."""
    if "\n" in gap:
        return gap
    return "" if dst in UNSPACED_LANGS else " "


class TranslateGemmaMLXEngine:
    """Native Apple Silicon MLX engine running local Google TranslateGemma-4B-IT."""

    def __init__(self, model_dir: str):
        import mlx.core as mx
        from mlx_lm import load, generate
        from mlx_lm.models.cache import (
            make_prompt_cache,
            trim_prompt_cache,
            can_trim_prompt_cache,
        )
        from mlx_lm.sample_utils import make_logits_processors, make_sampler

        self.mx = mx
        # Cap MLX Metal buffer cache so idle unified RAM stays bounded on 16GB Macs
        try:
            if hasattr(mx, "set_cache_limit"):
                mx.set_cache_limit(256 * 1024 * 1024)
            elif hasattr(mx, "metal") and hasattr(mx.metal, "set_cache_limit"):
                mx.metal.set_cache_limit(256 * 1024 * 1024)
        except Exception:
            pass
        self.generate = generate
        self.make_prompt_cache = make_prompt_cache
        self.trim_prompt_cache = trim_prompt_cache
        self.can_trim_prompt_cache = can_trim_prompt_cache
        self.sampler = make_sampler(temp=0.0)
        self.make_logits_processors = make_logits_processors
        self.token_scripts = None
        self.script_masks = {}  # allowed scripts -> penalty for every token
        self.model, self.tokenizer = load(model_dir)
        # Critical for Gemma 3 / TranslateGemma: stop immediately at <end_of_turn>
        # instead of generating repeated turn markers until max_tokens.
        self.tokenizer.add_eos_token("<end_of_turn>")
        self.lock = threading.Lock()
        self.prefix_cache = {}  # (src, dst) -> (kv_cache, prefix_len)

    def _prefix_prompt(self, src_code: str, dst_code: str) -> str:
        src_name = LANG_NAMES.get(src_code, src_code)
        dst_name = LANG_NAMES.get(dst_code, dst_code)
        return (
            "<bos><start_of_turn>user\n"
            f"You are a professional {src_name} ({src_code}) to {dst_name} ({dst_code}) translator. "
            f"Your goal is to accurately convey the meaning and nuances of the original {src_name} text "
            f"while adhering to {dst_name} grammar, vocabulary, and cultural sensitivities.\n"
            f"Produce only the {dst_name} translation, without any additional explanations or commentary. "
            f"Please translate the following {src_name} text into {dst_name}:\n\n\n"
        )

    def _get_prefix_cache_locked(self, src_code: str, dst_code: str):
        key = (src_code, dst_code)
        cached = self.prefix_cache.get(key)
        if cached is not None:
            return cached
        # Keep at most 2 active language-pair KV caches to keep memory footprint tiny
        if len(self.prefix_cache) >= 2:
            self.prefix_cache.clear()
        cache = self.make_prompt_cache(self.model)
        if not self.can_trim_prompt_cache(cache):
            return None
        prefix_ids = self.tokenizer.encode(
            self._prefix_prompt(src_code, dst_code),
            add_special_tokens=False,
        )
        _ = self.model(self.mx.array([prefix_ids]), cache=cache)
        self.mx.eval([c.state for c in cache])
        prefix_len = cache[0].offset
        self.prefix_cache[key] = (cache, prefix_len)
        return cache, prefix_len

    def _build_full_prompt(self, text: str, src_code: str, dst_code: str) -> str:
        messages = [
            {
                "role": "user",
                "content": [
                    {
                        "type": "text",
                        "source_lang_code": src_code,
                        "target_lang_code": dst_code,
                        "text": text,
                    }
                ],
            }
        ]
        try:
            return self.tokenizer.apply_chat_template(
                messages,
                tokenize=False,
                add_generation_prompt=True,
            )
        except Exception:
            return (
                self._prefix_prompt(src_code, dst_code)
                + f"{text.strip()}<end_of_turn>\n<start_of_turn>model\n"
            )

    def _clean_output(self, raw: str) -> str:
        text = raw.replace("<end_of_turn>", "").replace("<eos>", "").strip()
        if text.startswith("```") and text.endswith("```") and text.count("```") == 2:
            lines = text.splitlines()
            if len(lines) >= 3:
                text = "\n".join(lines[1:-1]).strip()
        return text

    def _keep_script(self, text: str, src_code: str, dst_code: str):
        """Logits processor that rules out letters of unrelated alphabets."""
        foreign = scripts_of(text) - SOURCE_SCRIPTS.get(src_code, set())
        allowed = frozenset(foreign | ({OWN_SCRIPT[dst_code]} if dst_code in OWN_SCRIPT else set()))
        mask = self.script_masks.get(allowed)
        if mask is None:
            if self.token_scripts is None:
                vocab = self.tokenizer.get_vocab()
                self.token_scripts = [(index, scripts_of(token)) for token, index in vocab.items()]
                self.token_scripts = [(index, scripts) for index, scripts in self.token_scripts if scripts]
            size = max(index for index, _ in self.token_scripts) + 1
            values = [0.0] * size
            for index, scripts in self.token_scripts:
                if not scripts <= allowed:
                    values[index] = float("-inf")
            if len(self.script_masks) >= 4:
                self.script_masks.clear()
            mask = self.script_masks[allowed] = self.mx.array(values)

        def processor(_, logits):
            known = mask.shape[0]
            return self.mx.concatenate([logits[..., :known] + mask, logits[..., known:]], axis=-1)

        return processor

    def _translate_chunk(self, chunk: str, src_code: str, dst_code: str) -> str:
        stripped = chunk.strip()
        if not stripped:
            return ""
        if dst_code in WIDELY_SPOKEN:
            return self._generate_chunk(stripped, src_code, dst_code)
        with self.lock:
            processors = [self._keep_script(stripped, src_code, dst_code)]
        output = self._generate_chunk(stripped, src_code, dst_code, processors)
        if is_stuck(output, stripped):
            processors += self.make_logits_processors(repetition_penalty=1.2, repetition_context_size=48)
            again = self._generate_chunk(stripped, src_code, dst_code, processors)
            if not is_stuck(again, stripped):
                return again
        return output

    def _generate_chunk(self, stripped: str, src_code: str, dst_code: str, processors=None) -> str:

        size = len(stripped) * (3 if src_code in DENSE_LANGS else 1)
        est_tokens = max(16, size // 2 + 24)
        max_tokens = min(2048, max(48, int(est_tokens * 2.6)))

        with self.lock:
            # Fast path: reuse pre-evaluated 70-token instruction KV cache for interactive requests
            # while staying strictly below Gemma 3's 1024-token sliding window.
            if len(stripped) <= 600:
                suffix_ids = self.tokenizer.encode(
                    stripped + "<end_of_turn>\n<start_of_turn>model\n",
                    add_special_tokens=False,
                )
                if len(suffix_ids) + max_tokens < 880:
                    cached = self._get_prefix_cache_locked(src_code, dst_code)
                    if cached is not None:
                        cache, prefix_len = cached
                        try:
                            raw = self.generate(
                                self.model,
                                self.tokenizer,
                                prompt=suffix_ids,
                                max_tokens=max_tokens,
                                sampler=self.sampler,
                                logits_processors=processors,
                                prompt_cache=cache,
                                verbose=False,
                            )
                            extra = cache[0].offset - prefix_len
                            if extra > 0:
                                self.trim_prompt_cache(cache, extra)
                            if cache[0].offset != prefix_len:
                                self.prefix_cache.pop((src_code, dst_code), None)
                            self._release_metal_cache()
                            return self._clean_output(raw)
                        except Exception:
                            self.prefix_cache.pop((src_code, dst_code), None)

            # Stateless full-prompt path for long texts
            prompt = self._build_full_prompt(stripped, src_code, dst_code)
            raw = self.generate(
                self.model,
                self.tokenizer,
                prompt=prompt,
                max_tokens=max_tokens,
                sampler=self.sampler,
                logits_processors=processors,
                verbose=False,
            )
            self._release_metal_cache()
        return self._clean_output(raw)

    def _release_metal_cache(self):
        try:
            if hasattr(self.mx, "clear_cache"):
                self.mx.clear_cache()
            elif hasattr(self.mx, "metal") and hasattr(self.mx.metal, "clear_cache"):
                self.mx.metal.clear_cache()
        except Exception:
            pass

    def translate(self, text: str, src_code: str, dst_code: str) -> str:
        stripped = text.strip()
        if not stripped or src_code == dst_code:
            return text

        limit = MAX_DENSE_CHUNK_CHARS if src_code in DENSE_LANGS else MAX_CHUNK_CHARS
        if len(stripped) <= limit:
            return self._translate_chunk(stripped, src_code, dst_code)

        out = []
        chunks = split_for_model(stripped, limit)
        for number, (chunk, gap) in enumerate(chunks, 1):
            out.append(self._translate_chunk(chunk, src_code, dst_code))
            if number < len(chunks):
                out.append(sentence_gap(gap, dst_code))
        return "".join(out)


# MARK: - Legacy CTranslate2 Pair Model Fallback (Intel Macs / Systems Without MLX)

class SimpleBPE:
    """Minimal subword-nmt BPE encoder fallback for legacy Argos models."""
    def __init__(self, codes_path: str):
        self.bpe_ranks = {}
        with open(codes_path, "r", encoding="utf-8") as f:
            lines = [line.strip() for line in f if line.strip() and not line.startswith("#")]
        for idx, line in enumerate(lines):
            parts = line.split()
            if len(parts) == 2:
                self.bpe_ranks[(parts[0], parts[1])] = idx
        self.cache = {}

    def _encode_word(self, word: str):
        if word in self.cache:
            return self.cache[word]
        if len(word) <= 1:
            return [word]
        symbols = list(word[:-1]) + [word[-1] + "</w>"]
        while True:
            pairs = [(symbols[i], symbols[i + 1]) for i in range(len(symbols) - 1)]
            best = None
            best_rank = 10**12
            for p in pairs:
                r = self.bpe_ranks.get(p)
                if r is not None and r < best_rank:
                    best_rank = r
                    best = p
            if best is None:
                break
            a, b = best
            merged = []
            i = 0
            while i < len(symbols):
                if i < len(symbols) - 1 and symbols[i] == a and symbols[i + 1] == b:
                    merged.append(a + b)
                    i += 2
                else:
                    merged.append(symbols[i])
                    i += 1
            symbols = merged
            if len(symbols) == 1:
                break
        if symbols[-1].endswith("</w>"):
            symbols[-1] = symbols[-1][:-4]
        out = [s + "@@" for s in symbols[:-1]] + [symbols[-1]]
        out = [t for t in out if t]
        self.cache[word] = out
        return out

    def encode(self, text: str):
        tokens = re.findall(r"\w+|[^\w\s]", text, re.UNICODE)
        res = []
        for tok in tokens:
            res.extend(self._encode_word(tok))
        return res

    def decode(self, tokens):
        joined = " ".join(tokens)
        joined = joined.replace("@@ ", "").replace("@@", "")
        joined = re.sub(r"\s+([.,!?;:%)\]}])", r"\1", joined)
        joined = re.sub(r"([(\[{])\s+", r"\1", joined)
        return joined.strip()


def clean_decoded_text(text: str) -> str:
    text = text.replace("\u2581", " ").replace("@@ ", "").replace("@@", "")
    text = re.sub(r"\s+([.,!?;:%)\]}»])", r"\1", text)
    text = re.sub(r"([(\[{«])\s+", r"\1", text)
    text = re.sub(r" {2,}", " ", text)
    return text.strip()


def split_sentences_smart(line: str):
    s = line.strip()
    if not s:
        return []
    protected = re.sub(
        r"\b(Mr|Mrs|Ms|Dr|Prof|Sr|Jr|St|vs|etc|eg|ie|e\.g|i\.e|т\.д|т\.п|т\.е|др|пр|см|стр|г|ул|д)\.",
        lambda m: m.group(0).replace(".", "\u0000"),
        s,
        flags=re.IGNORECASE,
    )
    # A new sentence starts with anything but a small letter; Chinese and Japanese need no space.
    parts = re.split(r"(?<=[。！？])\s*(?![」』）”。！？])|(?<=[.!?…।])\s+(?=[^\W_]|[\"«„“(\[¿¡])(?![a-zß-öø-ÿа-яёăâîșțœ])", protected)
    return [p.replace("\u0000", ".").strip() for p in parts if p.strip()]


# The pair models use their own names for Brazilian Portuguese and Chinese.
PAIR_CODES = {"pt-BR": "pb", "zh-Hans": "zh"}


class PairEngine:
    """Legacy Argos pair model fallback."""
    def __init__(self, model_dir: str):
        import ctranslate2
        import sentencepiece as spm

        self.translator = ctranslate2.Translator(
            os.path.join(model_dir, "model"),
            device="cpu",
            # As stored in the package: es_en is float32 and breaks when it is quantized.
            compute_type="default",
            inter_threads=2,
            intra_threads=4,
        )
        sp_path = os.path.join(model_dir, "sentencepiece.model")
        bpe_path = os.path.join(model_dir, "bpe.model")
        self.sp = None
        self.bpe = None
        if os.path.exists(sp_path):
            self.sp = spm.SentencePieceProcessor()
            self.sp.load(sp_path)
        elif os.path.exists(bpe_path):
            try:
                sp = spm.SentencePieceProcessor()
                sp.load(bpe_path)
                self.sp = sp
            except Exception:
                self.bpe = SimpleBPE(bpe_path)
        else:
            raise FileNotFoundError(f"No tokenizer found in {model_dir}")

    def translate_sentences(self, sentences):
        if not sentences:
            return []
        if self.sp is not None:
            encoded = [self.sp.encode(s, out_type=str) for s in sentences]
        else:
            encoded = [self.bpe.encode(s) for s in sentences]
        results = self.translator.translate_batch(encoded, beam_size=4, max_decoding_length=512)
        out = []
        for r in results:
            hyp = r.hypotheses[0] if r.hypotheses else []
            decoded = self.sp.decode(hyp) if self.sp is not None else self.bpe.decode(hyp)
            out.append(clean_decoded_text(decoded))
        return out


class OfflineTranslatorDaemon:
    def __init__(self, models_root: str):
        self.models_root = models_root
        self.gemma_dir = os.path.join(models_root, "translategemma_4b_4bit")
        self.gemma = None
        self.gemma_lock = threading.Lock()
        self.gemma_failed = False
        self.pair_cache = {}

    def has_gemma(self) -> bool:
        return (
            not self.gemma_failed
            and os.path.isfile(os.path.join(self.gemma_dir, "config.json"))
            and (
                os.path.isfile(os.path.join(self.gemma_dir, "model.safetensors"))
                or os.path.isfile(os.path.join(self.gemma_dir, "model.safetensors.index.json"))
            )
        )

    def _get_gemma(self):
        with self.gemma_lock:
            if self.gemma is None and self.has_gemma():
                try:
                    self.gemma = TranslateGemmaMLXEngine(self.gemma_dir)
                except Exception as exc:
                    sys.stderr.write(f"[KernoTranslator] MLX TranslateGemma init failed: {exc}\n")
                    sys.stderr.flush()
                    self.gemma_failed = True
                    return None
            return self.gemma

    def warm_async(self):
        if self.has_gemma():
            t = threading.Thread(target=self._safe_warm, daemon=True)
            t.start()

    def _safe_warm(self):
        try:
            self._get_gemma()
        except Exception:
            pass

    def _get_pair(self, pair: str) -> PairEngine:
        if pair not in self.pair_cache:
            model_dir = os.path.join(self.models_root, pair)
            if not os.path.isdir(model_dir):
                raise FileNotFoundError(f"Missing model: {pair}")
            self.pair_cache[pair] = PairEngine(model_dir)
        return self.pair_cache[pair]

    def _translate_lines(self, text: str, batch_fn, gap: str = " "):
        lines = text.split("\n")
        all_sentences = []
        line_counts = []
        for line in lines:
            if not line.strip():
                line_counts.append(0)
            else:
                sents = split_sentences_smart(line)
                line_counts.append(len(sents))
                all_sentences.extend(sents)
        translated = []
        chunk_size = 16
        for i in range(0, len(all_sentences), chunk_size):
            translated.extend(batch_fn(all_sentences[i : i + chunk_size]))
        rebuilt = []
        idx = 0
        for count in line_counts:
            if count == 0:
                rebuilt.append("")
            else:
                rebuilt.append(gap.join(translated[idx : idx + count]))
                idx += count
        return "\n".join(rebuilt)

    def translate(self, text: str, src: str, dst: str) -> str:
        if not text.strip() or src == dst:
            return text

        # Primary engine: Google TranslateGemma-4B-IT (4-bit MLX on Apple Silicon GPU)
        if src in SUPPORTED_LANGS and dst in SUPPORTED_LANGS and self.has_gemma():
            engine = self._get_gemma()
            if engine is not None:
                return engine.translate(text, src, dst)

        # Fallback: Argos CTranslate2 pair models, through English when there is no direct pair
        first, last = PAIR_CODES.get(src, src), PAIR_CODES.get(dst, dst)
        direct = os.path.isdir(os.path.join(self.models_root, f"{first}_{last}"))
        steps = [first, last] if direct or "en" in (first, last) else [first, "en", last]
        for a, b in zip(steps, steps[1:]):
            gap = sentence_gap(" ", dst if b == last else "en")
            text = self._translate_lines(text, self._get_pair(f"{a}_{b}").translate_sentences, gap)
        return text


def main():
    signal.signal(signal.SIGTERM, lambda *_: os._exit(0))
    signal.signal(signal.SIGINT, lambda *_: os._exit(0))
    if len(sys.argv) < 2:
        sys.stderr.write("Usage: worker.py <models_root>\n")
        sys.exit(1)
    daemon = OfflineTranslatorDaemon(sys.argv[1])
    # Signal readiness immediately, then warm TranslateGemma in background
    sys.stdout.write(json.dumps({"ready": True}) + "\n")
    sys.stdout.flush()
    daemon.warm_async()

    for raw in sys.stdin:
        raw = raw.strip()
        if not raw:
            continue
        req_id = None
        try:
            req = json.loads(raw)
            req_id = req.get("id")
            text = req.get("text", "")
            src = req.get("src", "en")
            dst = req.get("dst", "ru")
            result = daemon.translate(text, src, dst)
            resp = {"id": req_id, "ok": True, "text": result}
        except Exception as e:
            resp = {"id": req_id, "ok": False, "error": str(e)}
        sys.stdout.write(json.dumps(resp, ensure_ascii=False) + "\n")
        sys.stdout.flush()


if __name__ == "__main__":
    main()
