// SPDX-License-Identifier: MIT

#ifndef PRISM_SHERPA_ONNX_ABI_H
#define PRISM_SHERPA_ONNX_ABI_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct PrismSherpaFeatureConfig {
  int32_t sample_rate;
  int32_t feature_dim;
} PrismSherpaFeatureConfig;

typedef struct PrismSherpaOnlineTransducerModelConfig {
  const char *encoder;
  const char *decoder;
  const char *joiner;
} PrismSherpaOnlineTransducerModelConfig;

typedef struct PrismSherpaOnlineParaformerModelConfig {
  const char *encoder;
  const char *decoder;
} PrismSherpaOnlineParaformerModelConfig;

typedef struct PrismSherpaOnlineZipformer2CtcModelConfig {
  const char *model;
} PrismSherpaOnlineZipformer2CtcModelConfig;

typedef struct PrismSherpaOnlineNemoCtcModelConfig {
  const char *model;
} PrismSherpaOnlineNemoCtcModelConfig;

typedef struct PrismSherpaOnlineToneCtcModelConfig {
  const char *model;
} PrismSherpaOnlineToneCtcModelConfig;

typedef struct PrismSherpaKaldiModelConfig {
  const char *model_dir;
} PrismSherpaKaldiModelConfig;

typedef struct PrismSherpaOnlineModelConfigV203 {
  PrismSherpaOnlineTransducerModelConfig transducer;
  PrismSherpaOnlineParaformerModelConfig paraformer;
  PrismSherpaOnlineZipformer2CtcModelConfig zipformer2_ctc;
  const char *tokens;
  int32_t num_threads;
  const char *provider;
  int32_t debug;
  const char *model_type;
  const char *modeling_unit;
  const char *bpe_vocab;
  const char *tokens_buf;
  int32_t tokens_buf_size;
  PrismSherpaOnlineNemoCtcModelConfig nemo_ctc;
  PrismSherpaOnlineToneCtcModelConfig t_one_ctc;
} PrismSherpaOnlineModelConfigV203;

typedef struct PrismSherpaOnlineModelConfigV204 {
  PrismSherpaOnlineTransducerModelConfig transducer;
  PrismSherpaOnlineParaformerModelConfig paraformer;
  PrismSherpaOnlineZipformer2CtcModelConfig zipformer2_ctc;
  const char *tokens;
  int32_t num_threads;
  const char *provider;
  int32_t debug;
  const char *model_type;
  const char *modeling_unit;
  const char *bpe_vocab;
  const char *tokens_buf;
  int32_t tokens_buf_size;
  PrismSherpaOnlineNemoCtcModelConfig nemo_ctc;
  PrismSherpaOnlineToneCtcModelConfig t_one_ctc;
  PrismSherpaKaldiModelConfig kaldi;
} PrismSherpaOnlineModelConfigV204;

typedef struct PrismSherpaOnlineCtcFstDecoderConfig {
  const char *graph;
  int32_t max_active;
} PrismSherpaOnlineCtcFstDecoderConfig;

typedef struct PrismSherpaOfflineCtcFstDecoderConfig {
  const char *graph;
  int32_t max_active;
} PrismSherpaOfflineCtcFstDecoderConfig;

typedef struct PrismSherpaHomophoneReplacerConfig {
  const char *dict_dir;
  const char *lexicon;
  const char *rule_fsts;
} PrismSherpaHomophoneReplacerConfig;

typedef struct PrismSherpaOnlineRecognizerConfigV203 {
  PrismSherpaFeatureConfig feat_config;
  PrismSherpaOnlineModelConfigV203 model_config;
  const char *decoding_method;
  int32_t max_active_paths;
  int32_t enable_endpoint;
  float rule1_min_trailing_silence;
  float rule2_min_trailing_silence;
  float rule3_min_utterance_length;
  const char *hotwords_file;
  float hotwords_score;
  PrismSherpaOnlineCtcFstDecoderConfig ctc_fst_decoder_config;
  const char *rule_fsts;
  const char *rule_fars;
  float blank_penalty;
  const char *hotwords_buf;
  int32_t hotwords_buf_size;
  PrismSherpaHomophoneReplacerConfig hr;
} PrismSherpaOnlineRecognizerConfigV203;

typedef struct PrismSherpaOnlineRecognizerConfigV204 {
  PrismSherpaFeatureConfig feat_config;
  PrismSherpaOnlineModelConfigV204 model_config;
  const char *decoding_method;
  int32_t max_active_paths;
  int32_t enable_endpoint;
  float rule1_min_trailing_silence;
  float rule2_min_trailing_silence;
  float rule3_min_utterance_length;
  const char *hotwords_file;
  float hotwords_score;
  PrismSherpaOnlineCtcFstDecoderConfig ctc_fst_decoder_config;
  const char *rule_fsts;
  const char *rule_fars;
  float blank_penalty;
  const char *hotwords_buf;
  int32_t hotwords_buf_size;
  PrismSherpaHomophoneReplacerConfig hr;
} PrismSherpaOnlineRecognizerConfigV204;

typedef struct PrismSherpaOfflineTransducerModelConfig {
  const char *encoder;
  const char *decoder;
  const char *joiner;
} PrismSherpaOfflineTransducerModelConfig;

typedef struct PrismSherpaOfflineParaformerModelConfig {
  const char *model;
} PrismSherpaOfflineParaformerModelConfig;

typedef struct PrismSherpaOfflineNemoEncDecCtcModelConfig {
  const char *model;
} PrismSherpaOfflineNemoEncDecCtcModelConfig;

typedef struct PrismSherpaOfflineWhisperModelConfig {
  const char *encoder;
  const char *decoder;
  const char *language;
  const char *task;
  int32_t tail_paddings;
  int32_t enable_token_timestamps;
  int32_t enable_segment_timestamps;
} PrismSherpaOfflineWhisperModelConfig;

typedef struct PrismSherpaOfflineCanaryModelConfig {
  const char *encoder;
  const char *decoder;
  const char *src_lang;
  const char *tgt_lang;
  int32_t use_pnc;
} PrismSherpaOfflineCanaryModelConfig;

typedef struct PrismSherpaOfflineCohereTranscribeModelConfig {
  const char *encoder;
  const char *decoder;
  const char *language;
  int32_t use_punct;
  int32_t use_itn;
} PrismSherpaOfflineCohereTranscribeModelConfig;

typedef struct PrismSherpaOfflineFireRedAsrModelConfig {
  const char *encoder;
  const char *decoder;
} PrismSherpaOfflineFireRedAsrModelConfig;

typedef struct PrismSherpaOfflineFireRedAsrCtcModelConfig {
  const char *model;
} PrismSherpaOfflineFireRedAsrCtcModelConfig;

typedef struct PrismSherpaOfflineW2vBertCtcModelConfig {
  const char *model;
} PrismSherpaOfflineW2vBertCtcModelConfig;

typedef struct PrismSherpaOfflineMoonshineModelConfig {
  const char *preprocessor;
  const char *encoder;
  const char *uncached_decoder;
  const char *cached_decoder;
  const char *merged_decoder;
} PrismSherpaOfflineMoonshineModelConfig;

typedef struct PrismSherpaOfflineTdnnModelConfig {
  const char *model;
} PrismSherpaOfflineTdnnModelConfig;

typedef struct PrismSherpaOfflineLMConfig {
  const char *model;
  float scale;
} PrismSherpaOfflineLMConfig;

typedef struct PrismSherpaOfflineSenseVoiceModelConfig {
  const char *model;
  const char *language;
  int32_t use_itn;
} PrismSherpaOfflineSenseVoiceModelConfig;

typedef struct PrismSherpaOfflineDolphinModelConfig {
  const char *model;
} PrismSherpaOfflineDolphinModelConfig;

typedef struct PrismSherpaOfflineZipformerCtcModelConfig {
  const char *model;
} PrismSherpaOfflineZipformerCtcModelConfig;

typedef struct PrismSherpaOfflineWenetCtcModelConfig {
  const char *model;
} PrismSherpaOfflineWenetCtcModelConfig;

typedef struct PrismSherpaOfflineOmnilingualAsrCtcModelConfig {
  const char *model;
} PrismSherpaOfflineOmnilingualAsrCtcModelConfig;

typedef struct PrismSherpaOfflineFunASRNanoModelConfig {
  const char *encoder_adaptor;
  const char *llm;
  const char *embedding;
  const char *tokenizer;
  const char *system_prompt;
  const char *user_prompt;
  int32_t max_new_tokens;
  float temperature;
  float top_p;
  int32_t seed;
  const char *language;
  int32_t itn;
  const char *hotwords;
} PrismSherpaOfflineFunASRNanoModelConfig;

typedef struct PrismSherpaOfflineQwen3ASRModelConfig {
  const char *conv_frontend;
  const char *encoder;
  const char *decoder;
  const char *tokenizer;
  int32_t max_total_len;
  int32_t max_new_tokens;
  float temperature;
  float top_p;
  int32_t seed;
  const char *hotwords;
} PrismSherpaOfflineQwen3ASRModelConfig;

typedef struct PrismSherpaOfflineMedAsrCtcModelConfig {
  const char *model;
} PrismSherpaOfflineMedAsrCtcModelConfig;

typedef struct PrismSherpaOfflineModelConfigV203 {
  PrismSherpaOfflineTransducerModelConfig transducer;
  PrismSherpaOfflineParaformerModelConfig paraformer;
  PrismSherpaOfflineNemoEncDecCtcModelConfig nemo_ctc;
  PrismSherpaOfflineWhisperModelConfig whisper;
  PrismSherpaOfflineTdnnModelConfig tdnn;
  const char *tokens;
  int32_t num_threads;
  int32_t debug;
  const char *provider;
  const char *model_type;
  const char *modeling_unit;
  const char *bpe_vocab;
  const char *telespeech_ctc;
  PrismSherpaOfflineSenseVoiceModelConfig sense_voice;
  PrismSherpaOfflineMoonshineModelConfig moonshine;
  PrismSherpaOfflineFireRedAsrModelConfig fire_red_asr;
  PrismSherpaOfflineDolphinModelConfig dolphin;
  PrismSherpaOfflineZipformerCtcModelConfig zipformer_ctc;
  PrismSherpaOfflineCanaryModelConfig canary;
  PrismSherpaOfflineWenetCtcModelConfig wenet_ctc;
  PrismSherpaOfflineOmnilingualAsrCtcModelConfig omnilingual;
  PrismSherpaOfflineMedAsrCtcModelConfig medasr;
  PrismSherpaOfflineFunASRNanoModelConfig funasr_nano;
  PrismSherpaOfflineFireRedAsrCtcModelConfig fire_red_asr_ctc;
  PrismSherpaOfflineQwen3ASRModelConfig qwen3_asr;
  PrismSherpaOfflineCohereTranscribeModelConfig cohere_transcribe;
} PrismSherpaOfflineModelConfigV203;

typedef struct PrismSherpaOfflineModelConfigV204 {
  PrismSherpaOfflineTransducerModelConfig transducer;
  PrismSherpaOfflineParaformerModelConfig paraformer;
  PrismSherpaOfflineNemoEncDecCtcModelConfig nemo_ctc;
  PrismSherpaOfflineWhisperModelConfig whisper;
  PrismSherpaOfflineTdnnModelConfig tdnn;
  const char *tokens;
  int32_t num_threads;
  int32_t debug;
  const char *provider;
  const char *model_type;
  const char *modeling_unit;
  const char *bpe_vocab;
  const char *telespeech_ctc;
  PrismSherpaOfflineSenseVoiceModelConfig sense_voice;
  PrismSherpaOfflineMoonshineModelConfig moonshine;
  PrismSherpaOfflineFireRedAsrModelConfig fire_red_asr;
  PrismSherpaOfflineDolphinModelConfig dolphin;
  PrismSherpaOfflineZipformerCtcModelConfig zipformer_ctc;
  PrismSherpaOfflineCanaryModelConfig canary;
  PrismSherpaOfflineWenetCtcModelConfig wenet_ctc;
  PrismSherpaOfflineOmnilingualAsrCtcModelConfig omnilingual;
  PrismSherpaOfflineMedAsrCtcModelConfig medasr;
  PrismSherpaOfflineFunASRNanoModelConfig funasr_nano;
  PrismSherpaOfflineFireRedAsrCtcModelConfig fire_red_asr_ctc;
  PrismSherpaOfflineQwen3ASRModelConfig qwen3_asr;
  PrismSherpaOfflineCohereTranscribeModelConfig cohere_transcribe;
  PrismSherpaOfflineW2vBertCtcModelConfig w2v_bert_ctc;
  PrismSherpaKaldiModelConfig kaldi;
} PrismSherpaOfflineModelConfigV204;

typedef struct PrismSherpaOfflineRecognizerConfigV203 {
  PrismSherpaFeatureConfig feat_config;
  PrismSherpaOfflineModelConfigV203 model_config;
  PrismSherpaOfflineLMConfig lm_config;
  const char *decoding_method;
  int32_t max_active_paths;
  const char *hotwords_file;
  float hotwords_score;
  const char *rule_fsts;
  const char *rule_fars;
  float blank_penalty;
  PrismSherpaHomophoneReplacerConfig hr;
  PrismSherpaOfflineCtcFstDecoderConfig ctc_fst_decoder_config;
} PrismSherpaOfflineRecognizerConfigV203;

typedef struct PrismSherpaOfflineRecognizerConfigV204 {
  PrismSherpaFeatureConfig feat_config;
  PrismSherpaOfflineModelConfigV204 model_config;
  PrismSherpaOfflineLMConfig lm_config;
  const char *decoding_method;
  int32_t max_active_paths;
  const char *hotwords_file;
  float hotwords_score;
  const char *rule_fsts;
  const char *rule_fars;
  float blank_penalty;
  PrismSherpaHomophoneReplacerConfig hr;
  PrismSherpaOfflineCtcFstDecoderConfig ctc_fst_decoder_config;
} PrismSherpaOfflineRecognizerConfigV204;

typedef struct PrismSherpaSileroVadModelConfig {
  const char *model;
  float threshold;
  float min_silence_duration;
  float min_speech_duration;
  int32_t window_size;
  float max_speech_duration;
} PrismSherpaSileroVadModelConfig;

typedef struct PrismSherpaTenVadModelConfig {
  const char *model;
  float threshold;
  float min_silence_duration;
  float min_speech_duration;
  int32_t window_size;
  float max_speech_duration;
} PrismSherpaTenVadModelConfig;

typedef struct PrismSherpaVadModelConfig {
  PrismSherpaSileroVadModelConfig silero_vad;
  int32_t sample_rate;
  int32_t num_threads;
  const char *provider;
  int32_t debug;
  PrismSherpaTenVadModelConfig ten_vad;
} PrismSherpaVadModelConfig;

typedef struct PrismSherpaSpeechSegment {
  int64_t start;
  float *samples;
  int32_t n;
} PrismSherpaSpeechSegment;

int prism_sherpa_abi_marker(void);

#ifdef __cplusplus
}
#endif

#endif
