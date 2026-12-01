"""CPU-only text recognition, translation and transcription. Loads models on demand."""

import json
import hashlib
import re
from collections import OrderedDict
from dataclasses import dataclass, replace
from pathlib import Path
from functools import lru_cache

import numpy as np
from babel import Locale
from babel.core import UnknownLocaleError

UI_JA = {
    "復原": "元に戻す",
    "還原": "元に戻す",
    "取消": "キャンセル",
    "儲存": "保存",
    "提交": "送信",
    "檢視變更": "変更を確認",
    "undo": "元に戻す",
    "redo": "やり直す",
    "save": "保存",
    "cancel": "キャンセル",
}
NAMES = {
    "ja": "日文 日本語 Japanese",
    "zh-Hant": "繁體中文 中文繁體 Traditional Chinese",
    "zh-Hans": "简体中文 中文簡體 Simplified Chinese",
    "en": "英文 English",
    "da": "丹麥文 Danish",
    "ko": "韓文 한국어",
}
CJK = r"[\u3400-\u9fffぁ-ヿ]"


def compact_label(text):
    return re.sub(r"[\s、↶↺]+$", "", text.strip()).lower()


# The selected model declares its actual supported languages in its vocabulary.
@lru_cache(maxsize=1)
def language_codes(root):
    vocab = json.loads(
        (Path(root) / "translation/shared_vocabulary.json").read_text("utf-8")
    )
    return sorted({t[2:-2] for t in vocab if re.fullmatch(r"__[a-z]{2,3}__", t)})


@lru_cache(maxsize=1)
def speech_languages(root):
    tokenizer = json.loads((Path(root) / "speech/tokenizer.json").read_text("utf-8"))
    return sorted(
        {
            t["content"][2:-2]
            for t in tokenizer["added_tokens"]
            if re.fullmatch(r"<\|[a-z]{2,3}\|>", t["content"])
        }
    )


def names(code, display="zh_Hant_HK"):
    try:
        loc = Locale.parse(code.replace("-", "_"))
        return " · ".join(
            dict.fromkeys(
                [
                    loc.get_display_name(display),
                    loc.get_display_name("en"),
                    loc.get_display_name(loc),
                    code,
                ]
            )
        )
    except (ValueError, UnknownLocaleError):
        return code


def language_id(text, hint=None):
    if hint and hint != "auto":
        return hint
    prose = re.sub(r"[「『“][^」』”]*[」』”]|`[^`]*`", " ", text)
    if (
        re.search(r"[嘅哋喺佢咗啲冇嚟噉嗰嘢喎]|跟住|嗰個|唔係|唔使", prose)
        or compact_label(text) in UI_JA
        and re.search(r"[\u3400-\u9fff]", text)
    ):
        return "zh"
    if re.search(r"[ぁ-ヿ]", prose) or re.fullmatch(r"[一-龯]{1,16}", prose.strip()) and re.search(r"[駅働込畑峠栃辻発図転続]", prose):
        return "ja"
    if re.search(r"[가-힣]", prose):
        return "ko"
    # These common Chinese forms differ from modern Japanese written forms.
    if re.search(r"[這这們们說说譯译顯显發发裡兩两还讓让麼么嗎吗谁]", prose):
        return "zh"
    if text.strip().lower() in {
        "ok",
        "id",
        "zip",
        "undo",
        "redo",
        "go",
        "save",
        "to",
        "yes",
        "no",
        "edit",
        "add",
        "email",
        "name",
        "next",
        "back",
        "on",
        "off",
    }:
        return "en"
    from py3langid import classify

    return classify(prose.strip() or text)[0]


@dataclass(frozen=True)
class Line:
    text: str
    box: tuple
    line_height: int
    count: int = 1
    surface: tuple = ()


def caption_surface(image, box):
    x, y, right, bottom = box
    width, height = right - x, bottom - y
    pixels = image.load()
    corners = []
    for top in (-0.10, 0.60):
        for left in (0.01, 0.49):
            samples = [
                pixels[
                    min(image.width - 1, max(0, int(x + width * (left + i * 0.061)))),
                    min(image.height - 1, max(0, int(y + height * (top + j * 0.125)))),
                ][:3]
                for j in range(5)
                for i in range(9)
            ]
            corners.append(tuple(int(v) for v in np.median(samples, axis=0)))
    return tuple(corners)


def caption_ink(surface):
    rgb = np.asarray(surface, dtype=float) / 255.0
    linear = np.where(rgb <= 0.04045, rgb / 12.92, ((rgb + 0.055) / 1.055) ** 2.4)
    light = linear @ [0.2126, 0.7152, 0.0722]
    return (
        "black"
        if (light.min() + 0.05) / 0.05 >= 1.05 / (light.max() + 0.05)
        else "white"
    )


def paragraphs(rows, width):
    result = []
    previous = None
    for row in rows:
        x, y, r, b = row.box
        if previous:
            px, py, pr, pb = previous.box
            h = max(previous.line_height, row.line_height)
            same_row_neighbor = any(
                o is not row
                and o is not previous
                and (
                    y < (o.box[1] + o.box[3]) / 2 < b
                    or py < (o.box[1] + o.box[3]) / 2 < pb
                )
                for o in rows
            )
            if (
                len(previous.text) >= 18
                and pr - px >= 0.38 * width
                and abs(x - px) <= 0.025 * width
                and -0.12 * h <= y - pb <= 0.86 * h
                and min(previous.line_height, row.line_height) >= 0.72 * h
                and not same_row_neighbor
                and result[-1].count < 9
            ):
                a = result.pop()
                joiner = (
                    ""
                    if re.search(CJK + "$", a.text) and re.match(CJK, row.text)
                    else " "
                )
                result.append(
                    Line(
                        a.text + joiner + row.text,
                        (min(a.box[0], x), a.box[1], max(a.box[2], r), b),
                        a.line_height,
                        a.count + 1,
                    )
                )
            else:
                result.append(row)
        else:
            result.append(row)
        previous = row
    return result


class Engine:
    def __init__(self, root):
        self.root = Path(root)
        self.mt = self.sp = self.asr = self.ocr = None
        self.ocr_lang = None
        self.mixed_ocr = None
        self.alphabet = []
        self.readings = OrderedDict()

    def read_mixed_line(self, image, box, initial):
        from PIL import Image

        if compact_label(initial) in UI_JA:
            return initial
        if self.mixed_ocr is None:
            import onnxruntime as ort

            options = ort.SessionOptions()
            options.intra_op_num_threads = 3
            options.inter_op_num_threads = 1
            self.mixed_ocr = ort.InferenceSession(
                str(self.root / "ocr/mixed.onnx"),
                options,
                providers=["CPUExecutionProvider"],
            )
            chars = self.mixed_ocr.get_modelmeta().custom_metadata_map["character"]
            self.alphabet = [""] + chars.splitlines() + [" "]
        left, top, right, bottom = box
        pad = max(2, round((bottom - top) * 0.16))
        crop = image.crop(
            (
                max(0, left - pad),
                max(0, top - pad),
                min(image.width, right + pad),
                min(image.height, bottom + pad),
            )
        ).convert("RGB")
        key = (
            crop.size,
            hashlib.blake2b(crop.tobytes(), digest_size=16).digest(),
            initial,
        )
        if key in self.readings:
            self.readings.move_to_end(key)
            return self.readings[key]
        width = min(3072, max(8, round(48 * crop.width / crop.height)))
        pixels = np.asarray(
            crop.resize((width, 48), Image.Resampling.BILINEAR), dtype=np.float32
        )
        batch = np.ascontiguousarray(
            (pixels[:, :, ::-1].transpose(2, 0, 1)[None] / 127.5) - 1
        )
        scores = self.mixed_ocr.run(None, {self.mixed_ocr.get_inputs()[0].name: batch})[
            0
        ][0]
        tokens = scores.argmax(axis=1)
        keep = (tokens != 0) & (tokens != np.roll(tokens, 1))
        keep[0] = tokens[0] != 0
        if keep.any() and float(scores.max(axis=1)[keep].mean()) >= 0.76:
            reading = "".join(self.alphabet[i] for i in tokens[keep]).strip()
            if re.search(CJK, reading):
                initial = reading
        if len(self.readings) >= 128:
            self.readings.popitem(last=False)
        self.readings[key] = initial
        return initial

    def recognize(self, image, source="auto"):
        from tesserocr import PyTessBaseAPI, PSM, RIL

        # The four bundled OCR alphabets cover Latin, traditional/simplified Chinese and Japanese.
        lang = {
            "en": "eng",
            "ja": "jpn+eng",
            "zh-Hant": "chi_tra+eng",
            "zh-Hans": "chi_sim+eng",
            "zh": "chi_tra+chi_sim+eng",
        }.get(source, "eng+chi_tra+chi_sim+jpn")
        if lang != self.ocr_lang:
            if self.ocr:
                self.ocr.End()
            self.ocr = PyTessBaseAPI(
                path=str(self.root / "ocr"), lang=lang, psm=PSM.SPARSE_TEXT
            )
            self.ocr_lang = lang
        from PIL import Image

        # Preserve the original coordinates after improving recognition of small interface text.
        scale = 2 if image.height < 1000 and image.width < 2200 else 1
        img = (
            image.resize(
                (image.width * scale, image.height * scale), Image.Resampling.LANCZOS
            )
            if scale == 2
            else image
        )
        self.ocr.SetImage(img)
        self.ocr.Recognize()
        it = self.ocr.GetIterator()
        rows = []
        if it:
            while True:
                box = it.BoundingBox(RIL.TEXTLINE)
                if box:
                    text = (it.GetUTF8Text(RIL.TEXTLINE) or "").strip()
                    x, y, r, b = (round(n / scale) for n in box)
                    if (
                        r > x
                        and b > y
                        and source in ("auto", "zh-Hant", "zh-Hans", "zh", "ja")
                    ):
                        text = self.read_mixed_line(image, (x, y, r, b), text)
                    if text and r > x and b > y:
                        rows.append(Line(text, (x, y, r, b), b - y))
                if not it.Next(RIL.TEXTLINE):
                    break
        rgb = image if image.mode == "RGB" else image.convert("RGB")
        return [
            replace(row, surface=caption_surface(rgb, row.box))
            for row in paragraphs(rows, image.width)
        ]

    def translate(self, text, target, source=None):
        if not text.strip() or len(text) > 32000:
            raise ValueError("請輸入 1 至 32000 個字。")
        if not re.search(r"[^\W\d_]", text, re.UNICODE):
            return text
        src = language_id(text, source).split("-")[0]
        dest = target.split("-")[0]
        if dest == "ja" and compact_label(text) in UI_JA:
            return UI_JA[compact_label(text)]
        codes = language_codes(self.root)
        if src not in codes or dest not in codes:
            raise ValueError(
                f"本機模型未支援 {src} → {target}。請喺設定選擇原文及目標語言。"
            )
        if src == dest:
            out = text
        else:
            out = "\n".join(
                self.translate_line(line, src, dest) for line in text.splitlines()
            ).strip()
        if not out:
            raise ValueError("未有譯文，可重試或指定原文語言。")
        if target in ("zh-Hant", "zh-Hans"):
            from opencc import OpenCC

            out = OpenCC("s2t" if target == "zh-Hant" else "t2s").convert(out)
        return out

    def translate_line(self, line, src, dest):
        if not line.strip():
            return ""
        quotes = {}
        next_id = 7654301

        def keep_target_quote(match):
            nonlocal next_id
            phrase = match.group(0)
            # Kana and Hangul are strong evidence that this quotation is already in the target.
            if not (
                (dest == "ja" and re.search(r"[ぁ-ヿ]", phrase))
                or (dest == "ko" and re.search(r"[가-힣]", phrase))
            ):
                return phrase
            while str(next_id) in line:
                next_id += 1
            token = str(next_id)
            next_id += 1
            quotes[token] = phrase
            return "「" + token + "」"

        masked = re.sub(
            r'「[^」]+」|『[^』]+』|“[^”]+”|"[^"\n]+"', keep_target_quote, line
        )
        sentences = (
            re.split(r"(?<=[。！？；?!])\s*(?=[^\s。！？；?!])", masked)
            if src in ("zh", "ja")
            else [masked]
        )
        translated = []
        for sentence in sentences:
            markers = [token for token in quotes if "「" + token + "」" in sentence]
            result = self.model_text(sentence, src, dest)
            if markers and any(result.count(token) != 1 for token in markers):
                # Some language pairs discard or localize digits. Translate around those quotes instead.
                parts = re.split("(「(?:" + "|".join(markers) + ")」)", sentence)
                result = "".join(
                    quotes[part[1:-1]]
                    if part[1:-1] in markers
                    else self.model_text(part, src, dest)
                    for part in parts
                    if part
                )
            else:
                for token in markers:
                    result = re.sub(
                        r'[「『“"]?\s*' + token + r'\s*[」』”"]?',
                        lambda _: quotes[token],
                        result,
                        count=1,
                    )
            translated.append(result)
        return ("" if dest in ("ja", "zh") else " ").join(translated)

    def prepare_translation(self):
        if self.mt is None:
            import ctranslate2, sentencepiece

            self.sp = sentencepiece.SentencePieceProcessor(
                model_file=str(self.root / "translation/sentencepiece.bpe.model")
            )
            self.mt = ctranslate2.Translator(
                str(self.root / "translation"),
                device="cpu",
                compute_type="int8",
                intra_threads=4,
            )

    def model_text(self, text, src, dest):
        if not re.search(r"[^\W\d_]", text):
            return text
        if src == "zh":
            from opencc import OpenCC

            text = OpenCC("t2s").convert(text)
            # The training corpus uses written Chinese. Disambiguate the Cantonese adverb
            # before changes of state while retaining literal movement such as 跟住我.
            text = re.sub(
                r"(?:亦|都)跟住(?=消失|出现|更新|改变|变化|增加|减少|移动|关闭|打开|完成|停止)",
                "也随之",
                text,
            )
        self.prepare_translation()
        tokens = self.sp.encode(text, out_type=str)
        batches = [
            ["__" + src + "__"] + tokens[i : i + 256] + ["</s>"]
            for i in range(0, len(tokens), 256)
        ]
        results = self.mt.translate_batch(
            batches,
            target_prefix=[["__" + dest + "__"]] * len(batches),
            beam_size=3,
            max_decoding_length=512,
        )
        return " ".join(
            self.sp.decode(item.hypotheses[0][1:]).strip() for item in results
        )

    def transcribe(self, audio, rate, language="auto"):
        from faster_whisper import WhisperModel

        if len(audio) < rate * 0.15:
            raise ValueError("錄音太短。")
        samples = np.asarray(audio, dtype="float32")
        if samples.ndim == 2:
            samples = samples[:, np.argmax(np.mean(samples**2, axis=0))]
        if not np.isfinite(samples).all() or np.sqrt(np.mean(samples**2)) < 0.0005:
            raise ValueError("咪高峰未收到聲音。")
        if rate != 16000:
            samples = np.interp(
                np.arange(round(len(samples) * 16000 / rate)) * rate / 16000,
                np.arange(len(samples)),
                samples,
            ).astype("float32")
        if self.asr is None:
            self.asr = WhisperModel(
                str(self.root / "speech"),
                device="cpu",
                compute_type="int8",
                cpu_threads=4,
                local_files_only=True,
            )
        spoken = language.split("-")[0] if language != "auto" else None
        parts, info = self.asr.transcribe(
            samples,
            language="zh" if spoken == "yue" else spoken,
            beam_size=3,
            condition_on_previous_text=False,
            vad_filter=True,
        )
        text = " ".join(p.text.strip() for p in parts if p.text.strip()).strip()
        if not text:
            raise ValueError("未認到說話，請檢查輸入裝置。")
        if info.language == "zh":
            from opencc import OpenCC

            text = OpenCC("s2t").convert(text)
        return text, info.language
