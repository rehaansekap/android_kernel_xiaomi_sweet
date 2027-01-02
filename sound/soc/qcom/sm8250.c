// SPDX-License-Identifier: GPL-2.0
// Copyright (c) 2020, Linaro Limited

#include <dt-bindings/sound/qcom,q6afe.h>
#include <linux/module.h>
#include <linux/platform_device.h>
#include <linux/of.h>
#include <linux/string.h>
#include <sound/soc.h>
#include <sound/soc-dapm.h>
#include <sound/pcm.h>
#include <sound/pcm_params.h>
#include <linux/soundwire/sdw.h>
#include <sound/jack.h>
#include <linux/input-event-codes.h>
#include "qdsp6/q6afe.h"
#include "common.h"
#include "usb_offload_utils.h"
#include "sdw.h"

#define MI2S_BCLK_RATE		1536000

#if IS_ENABLED(CONFIG_SND_SOC_FS1815)
extern void fsm_speaker_onn(void);
extern void fsm_speaker_off(void);
#endif

/*
 * sweet (sweet): el MI2S primario de los AW88263S va a 96 kHz, 2 canales y
 * 24 bits en ranuras de 32 (BCLK 6,144 MHz), como en el 4.14: sm6150.c empieza
 * en S16_LE, pero la HAL de la ROM lo pone en S24_LE.
 *
 * No es solo calidad: con el puerto a 16 bits, la señal del módulo de
 * ultrasonido del ADSP (q6mius.c), que debía ser inaudible, sale como ruido
 * entre 1 y 10 kHz más fuerte que la música. Con ranuras de 32 no se oye.
 */
static unsigned int vx_mi2s_bits = 24;
module_param(vx_mi2s_bits, uint, 0644);
static unsigned int vx_mi2s_rate = 96000;
module_param(vx_mi2s_rate, uint, 0644);

static unsigned int vx_mi2s_bclk(void)
{
	/* Como get_mi2s_bits_per_sample(): 24 bits ocupan una ranura de 32 */
	return vx_mi2s_rate * 2 * (vx_mi2s_bits == 16 ? 16 : 32);
}

/*
 * Configuración de los backends que la HAL de la ROM ajusta con los controles
 * «... SampleRate / Format / Channels» (los mismos que el sm6150.c del 4.14).
 * Sin estos controles la HAL no puede poner el tono de ultrasonido a 96 kHz
 * (usecase 71: 96 kHz/24 bits/1 canal para handset, 2 para altavoz) y el
 * fixup lo bajaba a 48 kHz/16 bits: el tono se volvía audible como pop.
 */
struct vx_be_cfg {
	unsigned int rate;
	unsigned int bits;
	unsigned int channels;
};

static struct vx_be_cfg vx_wsa_rx0 = { 48000, 16, 2 };
static struct vx_be_cfg vx_rx0 = { 48000, 16, 2 };
static struct vx_be_cfg vx_tx3 = { 48000, 16, 2 };
static struct vx_be_cfg vx_tx4 = { 96000, 16, 1 };
static struct vx_be_cfg vx_mi2s_cfg = { 48000, 16, 2 };

static const char * const vx_fmt_text[] = { "S16_LE", "S24_LE", "S24_3LE", "S32_LE" };
static const char * const vx_ch_text[] = { "One", "Two" };
static const char * const vx_rate_text[] = {
	"KHZ_8", "KHZ_11P025", "KHZ_16", "KHZ_22P05", "KHZ_32", "KHZ_44P1",
	"KHZ_48", "KHZ_88P2", "KHZ_96", "KHZ_176P4", "KHZ_192",
	"KHZ_352P8", "KHZ_384"
};
static SOC_ENUM_SINGLE_EXT_DECL(vx_fmt_enum, vx_fmt_text);
static SOC_ENUM_SINGLE_EXT_DECL(vx_ch_enum, vx_ch_text);
static SOC_ENUM_SINGLE_EXT_DECL(vx_rate_enum, vx_rate_text);

static const unsigned int vx_rate_vals[] = {
	8000, 11025, 16000, 22050, 32000, 44100, 48000, 88200, 96000,
	176400, 192000, 352800, 384000
};

static unsigned int vx_rate_idx(unsigned int rate)
{
	unsigned int i;

	for (i = 0; i < ARRAY_SIZE(vx_rate_vals); i++)
		if (vx_rate_vals[i] == rate)
			return i;
	return 6;
}

static unsigned int vx_fmt_idx(unsigned int bits)
{
	switch (bits) {
	case 24:
		return 1;
	case 32:
		return 3;
	case 16:
	default:
		return 0;
	}
}

static unsigned int vx_fmt_bits(unsigned int idx)
{
	switch (idx) {
	case 1:
	case 2:
		return 24;
	case 3:
		return 32;
	case 0:
	default:
		return 16;
	}
}

static unsigned int vx_fmt_code(unsigned int bits)
{
	return bits == 32 ? SNDRV_PCM_FORMAT_S32_LE :
	       bits == 24 ? SNDRV_PCM_FORMAT_S24_LE :
	       SNDRV_PCM_FORMAT_S16_LE;
}

static struct vx_be_cfg *vx_cfg_from_name(const char *name)
{
	if (strstr(name, "WSA_CDC_DMA_RX_0"))
		return &vx_wsa_rx0;
	if (strstr(name, "RX_CDC_DMA_RX_0"))
		return &vx_rx0;
	if (strstr(name, "TX_CDC_DMA_TX_3"))
		return &vx_tx3;
	if (strstr(name, "TX_CDC_DMA_TX_4"))
		return &vx_tx4;
	if (strstr(name, "PRIM_MI2S_RX"))
		return &vx_mi2s_cfg;
	return NULL;
}

static int vx_be_enum_get(struct snd_kcontrol *kcontrol,
			  struct snd_ctl_elem_value *ucontrol)
{
	struct vx_be_cfg *cfg = vx_cfg_from_name(kcontrol->id.name);

	if (!cfg)
		return -EINVAL;
	if (strstr(kcontrol->id.name, "Channels"))
		ucontrol->value.enumerated.item[0] = cfg->channels - 1;
	else if (strstr(kcontrol->id.name, "Format"))
		ucontrol->value.enumerated.item[0] = vx_fmt_idx(cfg->bits);
	else
		ucontrol->value.enumerated.item[0] = vx_rate_idx(cfg->rate);
	return 0;
}

static int vx_be_enum_put(struct snd_kcontrol *kcontrol,
			  struct snd_ctl_elem_value *ucontrol)
{
	struct vx_be_cfg *cfg = vx_cfg_from_name(kcontrol->id.name);
	unsigned int v = ucontrol->value.enumerated.item[0];

	if (!cfg)
		return -EINVAL;
	if (strstr(kcontrol->id.name, "Channels")) {
		if (v > 1)
			v = 1;
		cfg->channels = v + 1;
	} else if (strstr(kcontrol->id.name, "Format")) {
		if (v >= ARRAY_SIZE(vx_fmt_text))
			v = 0;
		cfg->bits = vx_fmt_bits(v);
	} else {
		if (v >= ARRAY_SIZE(vx_rate_vals))
			v = 6;
		cfg->rate = vx_rate_vals[v];
	}
	if (cfg == &vx_mi2s_cfg) {
		vx_mi2s_rate = cfg->rate;
		vx_mi2s_bits = cfg->bits;
	}
	return 1;
}

struct sm8250_snd_data {
	bool stream_prepared[AFE_PORT_MAX];
	struct snd_soc_card *card;
	struct snd_soc_jack jack;
	struct snd_soc_jack usb_offload_jack;
	bool usb_offload_jack_setup;
	struct snd_soc_jack dp_jack;
	bool jack_setup;
	unsigned int mi2s_clk_count[3];	/* PRI, SEC, TER */
};

/*
 * sweet (sweet): el reloj de bits del MI2S se enciende en el AFE del ADSP al
 * abrir el stream y upstream no lo apagaba nunca. Con el reloj de LPASS en
 * marcha el ADSP no vuelve a dormir tras el primer sonido por el altavoz
 * (qcom_stats/adsp congelado; sin aosd/cxsd). Como sdm845.c y el
 * msm_mi2s_snd_shutdown del 4.14: se cuenta por MI2S y se apaga (freq 0) al
 * cerrar el último stream.
 */
static int vx_mi2s_idx(int dai_id, int *clk_id)
{
	switch (dai_id) {
	case PRIMARY_MI2S_RX:
		*clk_id = Q6AFE_LPASS_CLK_ID_PRI_MI2S_IBIT;
		return 0;
	case SECONDARY_MI2S_RX:
		*clk_id = Q6AFE_LPASS_CLK_ID_SEC_MI2S_IBIT;
		return 1;
	case TERTIARY_MI2S_RX:
		*clk_id = Q6AFE_LPASS_CLK_ID_TER_MI2S_IBIT;
		return 2;
	}
	return -1;
}

static int sm8250_snd_init(struct snd_soc_pcm_runtime *rtd)
{
	struct sm8250_snd_data *data = snd_soc_card_get_drvdata(rtd->card);
	struct snd_soc_dai *cpu_dai = snd_soc_rtd_to_cpu(rtd, 0);

	switch (cpu_dai->id) {
	case DISPLAY_PORT_RX:
		return qcom_snd_dp_jack_setup(rtd, &data->dp_jack, 0);
	case USB_RX:
		return qcom_snd_usb_offload_jack_setup(rtd, &data->usb_offload_jack,
						       &data->usb_offload_jack_setup);
	default:
		return qcom_snd_wcd_jack_setup(rtd, &data->jack, &data->jack_setup);
	}
}

static void sm8250_snd_exit(struct snd_soc_pcm_runtime *rtd)
{
	struct sm8250_snd_data *data = snd_soc_card_get_drvdata(rtd->card);
	struct snd_soc_dai *cpu_dai = snd_soc_rtd_to_cpu(rtd, 0);

	if (cpu_dai->id == USB_RX)
		qcom_snd_usb_offload_jack_remove(rtd,
						 &data->usb_offload_jack_setup);

}

static int sm8250_be_hw_params_fixup(struct snd_soc_pcm_runtime *rtd,
				     struct snd_pcm_hw_params *params)
{
	struct snd_interval *rate = hw_param_interval(params,
					SNDRV_PCM_HW_PARAM_RATE);
	struct snd_interval *channels = hw_param_interval(params,
					SNDRV_PCM_HW_PARAM_CHANNELS);
	struct snd_mask *fmt = hw_param_mask(params, SNDRV_PCM_HW_PARAM_FORMAT);
	struct snd_soc_dai *cpu_dai = snd_soc_rtd_to_cpu(rtd, 0);

	struct vx_be_cfg *cfg = NULL;

	switch (cpu_dai->id) {
	case WSA_CODEC_DMA_RX_0:
		cfg = &vx_wsa_rx0;
		break;
	case RX_CODEC_DMA_RX_0:
		cfg = &vx_rx0;
		break;
	case TX_CODEC_DMA_TX_3:
		cfg = &vx_tx3;
		break;
	case TX_CODEC_DMA_TX_4:
		cfg = &vx_tx4;
		break;
	case PRIMARY_MI2S_RX:
		cfg = &vx_mi2s_cfg;
		break;
	default:
		break;
	}

	if (cfg) {
#if IS_ENABLED(CONFIG_SND_SOC_FS1815)
		if (cpu_dai->id == PRIMARY_MI2S_RX)
			fsm_speaker_onn();
#endif
		rate->min = rate->max = cfg->rate;
		channels->min = channels->max = cfg->channels;
		snd_mask_none(fmt);
		snd_mask_set_format(fmt, vx_fmt_code(cfg->bits));
		return 0;
	}

	/* Resto de backends: como upstream (48 kHz, 2 canales). */
	rate->min = rate->max = 48000;
	channels->min = channels->max = 2;
	return 0;
}

static int sm8250_snd_startup(struct snd_pcm_substream *substream)
{
	unsigned int fmt = SND_SOC_DAIFMT_BP_FP;
	unsigned int codec_dai_fmt = SND_SOC_DAIFMT_BC_FC;
	struct snd_soc_pcm_runtime *rtd = snd_soc_substream_to_rtd(substream);
	struct snd_soc_dai *cpu_dai = snd_soc_rtd_to_cpu(rtd, 0);
	struct snd_soc_dai *codec_dai = snd_soc_rtd_to_codec(rtd, 0);
	struct sm8250_snd_data *data = snd_soc_card_get_drvdata(rtd->card);
	int clk_id, i = vx_mi2s_idx(cpu_dai->id, &clk_id);
	int ret;

	if (i >= 0)
		data->mi2s_clk_count[i]++;

	switch (cpu_dai->id) {
	case PRIMARY_MI2S_RX:
		codec_dai_fmt |= SND_SOC_DAIFMT_NB_NF | SND_SOC_DAIFMT_I2S;
		snd_soc_dai_set_sysclk(cpu_dai,
			Q6AFE_LPASS_CLK_ID_PRI_MI2S_IBIT,
			vx_mi2s_bclk(), SNDRV_PCM_STREAM_PLAYBACK);
		snd_soc_dai_set_fmt(cpu_dai, fmt);
		snd_soc_dai_set_fmt(codec_dai, codec_dai_fmt);
#if IS_ENABLED(CONFIG_SND_SOC_FS1815)
		fsm_speaker_onn();
#endif
		break;
	case SECONDARY_MI2S_RX:
		codec_dai_fmt |= SND_SOC_DAIFMT_NB_NF | SND_SOC_DAIFMT_I2S;
		snd_soc_dai_set_sysclk(cpu_dai,
			Q6AFE_LPASS_CLK_ID_SEC_MI2S_IBIT,
			MI2S_BCLK_RATE, SNDRV_PCM_STREAM_PLAYBACK);
		snd_soc_dai_set_fmt(cpu_dai, fmt);
		snd_soc_dai_set_fmt(codec_dai, codec_dai_fmt);
		break;
	case TERTIARY_MI2S_RX:
		codec_dai_fmt |= SND_SOC_DAIFMT_NB_NF | SND_SOC_DAIFMT_I2S;
		snd_soc_dai_set_sysclk(cpu_dai,
			Q6AFE_LPASS_CLK_ID_TER_MI2S_IBIT,
			MI2S_BCLK_RATE, SNDRV_PCM_STREAM_PLAYBACK);
		snd_soc_dai_set_fmt(cpu_dai, fmt);
		snd_soc_dai_set_fmt(codec_dai, codec_dai_fmt);
		break;
	default:
		break;
	}

	ret = qcom_snd_sdw_startup(substream);
	if (ret && i >= 0 && --data->mi2s_clk_count[i] == 0)
		snd_soc_dai_set_sysclk(cpu_dai, clk_id, 0,
				       SNDRV_PCM_STREAM_PLAYBACK);
	return ret;
}

static void sm8250_snd_shutdown(struct snd_pcm_substream *substream)
{
	struct snd_soc_pcm_runtime *rtd = snd_soc_substream_to_rtd(substream);
	struct snd_soc_dai *cpu_dai = snd_soc_rtd_to_cpu(rtd, 0);
	struct sm8250_snd_data *data = snd_soc_card_get_drvdata(rtd->card);
	int clk_id, i = vx_mi2s_idx(cpu_dai->id, &clk_id);

#if IS_ENABLED(CONFIG_SND_SOC_FS1815)
	if (cpu_dai->id == PRIMARY_MI2S_RX)
		fsm_speaker_off();
#endif

	if (i >= 0 && data->mi2s_clk_count[i] && --data->mi2s_clk_count[i] == 0)
		snd_soc_dai_set_sysclk(cpu_dai, clk_id, 0,
				       SNDRV_PCM_STREAM_PLAYBACK);

	qcom_snd_sdw_shutdown(substream);
}

static int sm8250_snd_prepare(struct snd_pcm_substream *substream)
{
	struct snd_soc_pcm_runtime *rtd = snd_soc_substream_to_rtd(substream);
	struct snd_soc_dai *cpu_dai = snd_soc_rtd_to_cpu(rtd, 0);
	struct sm8250_snd_data *data = snd_soc_card_get_drvdata(rtd->card);

	return qcom_snd_sdw_prepare(substream, &data->stream_prepared[cpu_dai->id]);
}

static int sm8250_snd_hw_free(struct snd_pcm_substream *substream)
{
	struct snd_soc_pcm_runtime *rtd = snd_soc_substream_to_rtd(substream);
	struct sm8250_snd_data *data = snd_soc_card_get_drvdata(rtd->card);
	struct snd_soc_dai *cpu_dai = snd_soc_rtd_to_cpu(rtd, 0);

#if IS_ENABLED(CONFIG_SND_SOC_FS1815)
	if (cpu_dai->id == PRIMARY_MI2S_RX)
		fsm_speaker_off();
#endif

	return qcom_snd_sdw_hw_free(substream, &data->stream_prepared[cpu_dai->id]);
}

/*
 * sweet: el micro de la proximidad va por el decimador 4 y el ADSP tiene que
 * saberlo (máscara 0x10); sin decírselo escucharía el 0, que es el de las
 * llamadas. Como msm_snd_cdc_dma_hw_params del 4.14, solo para este puerto.
 */
static int sm8250_snd_hw_params(struct snd_pcm_substream *substream,
				struct snd_pcm_hw_params *params)
{
	struct snd_soc_pcm_runtime *rtd = snd_soc_substream_to_rtd(substream);
	struct snd_soc_dai *cpu_dai = snd_soc_rtd_to_cpu(rtd, 0);
	struct snd_soc_dai *codec_dai;
	int i;

	if (cpu_dai->id != TX_CODEC_DMA_TX_4)
		return 0;

	for_each_rtd_codec_dais(rtd, i, codec_dai) {
		unsigned int tx = 0, tx_num = 0, rx = 0, rx_num = 0;

		if (!snd_soc_dai_get_channel_map(codec_dai, &tx_num, &tx,
						 &rx_num, &rx) && tx_num)
			return snd_soc_dai_set_channel_map(cpu_dai, tx_num, &tx,
							   0, NULL);
	}

	return 0;
}

static const struct snd_soc_ops sm8250_be_ops = {
	.startup = sm8250_snd_startup,
	.hw_params = sm8250_snd_hw_params,
	.shutdown = sm8250_snd_shutdown,
	.hw_free = sm8250_snd_hw_free,
	.prepare = sm8250_snd_prepare,
};

static void sm8250_add_be_ops(struct snd_soc_card *card)
{
	struct snd_soc_dai_link *link;
	int i;

	for_each_card_prelinks(card, i, link) {
		if (link->no_pcm == 1) {
			link->init = sm8250_snd_init;
			link->exit = sm8250_snd_exit;
			link->be_hw_params_fixup = sm8250_be_hw_params_fixup;
			link->ops = &sm8250_be_ops;
		} else {
			/*
			 * sweet: como los 74 enlaces de sm6150.c (4.14). Sin esto
			 * el camino del FE sigue vivo 5 s y al cerrar se corta el
			 * bus SoundWire antes que el amplificador: un «pum» en los
			 * cascos a los 3 s de pausar (medido: 11 ms antes; ahora,
			 * 24 ms después).
			 */
			link->ignore_pmdown_time = 1;
		}
	}
}

/*
 * The vendor audio HAL (msm8974/platform.c: init_be_dai_name_table) reads
 * a "Backend DAI Name Table" mixer control to map the interface strings in
 * audio_platform_info_intcodec.xml ("RX_CDC_DMA_RX_0", ...) to the ADSP
 * backend id that it puts into the "Audio Stream N App Type Cfg" control.
 * Without this control platform_get_snd_device_backend_index() fails with
 * -EFAULT and send_app_type_cfg_for_device() logs "Couldn't get the backend
 * index ... ret=-14" (speaker stays silent on the ROM HAL).  The numeric
 * ids are the 4.14 MSM_BACKEND_DAI_* enum values; the struct layout must
 * match HAL's struct be_dai_name_struct { u32 be_id; char be_name[24]; }.
 */
struct vx_be_dai_name {
	u32 be_id;
	char be_name[24];
} __packed;

static const struct vx_be_dai_name vx_be_dai_names[] = {
	{ 170, "RX_CDC_DMA_RX_0" },
	{ 172, "RX_CDC_DMA_RX_1" },
	{ 174, "RX_CDC_DMA_RX_2" },
	{ 176, "RX_CDC_DMA_RX_3" },
	{ 171, "TX_CDC_DMA_TX_0" },
	{ 173, "TX_CDC_DMA_TX_1" },
	{ 175, "TX_CDC_DMA_TX_2" },
	{ 177, "TX_CDC_DMA_TX_3" },
	{ 179, "TX_CDC_DMA_TX_4" },
	{ 163, "WSA_CDC_DMA_RX_0" },
	{ 32, "SLIMBUS_7_RX" },
	{ 33, "SLIMBUS_7_TX" },
	{ 43, "PRI_MI2S_RX" },
	{ 44, "PRI_MI2S_TX" },
	{ 17, "MI2S_RX" },
	{ 135, "INT_BT_A2DP_RX" },
};

static int vx_be_dai_table_info(struct snd_kcontrol *kcontrol,
				struct snd_ctl_elem_info *uinfo)
{
	uinfo->type = SNDRV_CTL_ELEM_TYPE_BYTES;
	uinfo->count = sizeof(vx_be_dai_names);
	return 0;
}

static int vx_be_dai_table_get(struct snd_kcontrol *kcontrol,
			       struct snd_ctl_elem_value *ucontrol)
{
	memcpy(ucontrol->value.bytes.data, vx_be_dai_names,
	       sizeof(vx_be_dai_names));
	return 0;
}

static const struct snd_kcontrol_new vx_be_cfg_controls[] = {
	SOC_ENUM_EXT("WSA_CDC_DMA_RX_0 Channels", vx_ch_enum,
		     vx_be_enum_get, vx_be_enum_put),
	SOC_ENUM_EXT("WSA_CDC_DMA_RX_0 Format", vx_fmt_enum,
		     vx_be_enum_get, vx_be_enum_put),
	SOC_ENUM_EXT("WSA_CDC_DMA_RX_0 SampleRate", vx_rate_enum,
		     vx_be_enum_get, vx_be_enum_put),
	SOC_ENUM_EXT("RX_CDC_DMA_RX_0 Channels", vx_ch_enum,
		     vx_be_enum_get, vx_be_enum_put),
	SOC_ENUM_EXT("RX_CDC_DMA_RX_0 Format", vx_fmt_enum,
		     vx_be_enum_get, vx_be_enum_put),
	SOC_ENUM_EXT("RX_CDC_DMA_RX_0 SampleRate", vx_rate_enum,
		     vx_be_enum_get, vx_be_enum_put),
	SOC_ENUM_EXT("TX_CDC_DMA_TX_3 Channels", vx_ch_enum,
		     vx_be_enum_get, vx_be_enum_put),
	SOC_ENUM_EXT("TX_CDC_DMA_TX_3 Format", vx_fmt_enum,
		     vx_be_enum_get, vx_be_enum_put),
	SOC_ENUM_EXT("TX_CDC_DMA_TX_3 SampleRate", vx_rate_enum,
		     vx_be_enum_get, vx_be_enum_put),
	SOC_ENUM_EXT("TX_CDC_DMA_TX_4 Channels", vx_ch_enum,
		     vx_be_enum_get, vx_be_enum_put),
	SOC_ENUM_EXT("TX_CDC_DMA_TX_4 Format", vx_fmt_enum,
		     vx_be_enum_get, vx_be_enum_put),
	SOC_ENUM_EXT("TX_CDC_DMA_TX_4 SampleRate", vx_rate_enum,
		     vx_be_enum_get, vx_be_enum_put),
	SOC_ENUM_EXT("PRIM_MI2S_RX Channels", vx_ch_enum,
		     vx_be_enum_get, vx_be_enum_put),
	SOC_ENUM_EXT("PRIM_MI2S_RX Format", vx_fmt_enum,
		     vx_be_enum_get, vx_be_enum_put),
	SOC_ENUM_EXT("PRIM_MI2S_RX SampleRate", vx_rate_enum,
		     vx_be_enum_get, vx_be_enum_put),
};

static const struct snd_kcontrol_new vx_be_dai_controls[] = {
	{
		.iface = SNDRV_CTL_ELEM_IFACE_MIXER,
		.name = "Backend DAI Name Table",
		.access = SNDRV_CTL_ELEM_ACCESS_READ,
		.info = vx_be_dai_table_info,
		.get = vx_be_dai_table_get,
	},
};

static int sm8250_platform_probe(struct platform_device *pdev)
{
	struct snd_soc_card *card;
	struct sm8250_snd_data *data;
	struct device *dev = &pdev->dev;
	int ret;

	/*
	 * sweet (Redmi Note 10 Pro) uses AW88263S on the primary MI2S at
	 * 96 kHz/24-bit.  sweet2 uses a FourSemi FS1815, whose firmware and
	 * driver (fsm_core.c: g_fsm_config.i2s_bclk = 1536000, srate = 48000)
	 * expect plain 48 kHz/16-bit I2S.  Keep the 96k tuning only for sweet.
	 */
	if (of_machine_is_compatible("xiaomi,sweet2")) {
		vx_mi2s_rate = 48000;
		vx_mi2s_bits = 16;
	}
	vx_mi2s_cfg.rate = vx_mi2s_rate;
	vx_mi2s_cfg.bits = vx_mi2s_bits;
	vx_mi2s_cfg.channels = 2;

	card = devm_kzalloc(dev, sizeof(*card), GFP_KERNEL);
	if (!card)
		return -ENOMEM;

	card->owner = THIS_MODULE;
	/* Allocate the private data */
	data = devm_kzalloc(dev, sizeof(*data), GFP_KERNEL);
	if (!data)
		return -ENOMEM;

	card->dev = dev;
	dev_set_drvdata(dev, card);
	snd_soc_card_set_drvdata(card, data);
	ret = qcom_snd_parse_of(card);
	if (ret)
		return ret;

	card->driver_name = of_device_get_match_data(dev);
	sm8250_add_be_ops(card);
	ret = devm_snd_soc_register_card(dev, card);
	if (!ret) {
		int err = snd_soc_add_card_controls(card, vx_be_dai_controls,
						   ARRAY_SIZE(vx_be_dai_controls));

		if (err)
			dev_warn(dev, "no se pudo añadir Backend DAI Name Table: %d\n",
				 err);
		err = snd_soc_add_card_controls(card, vx_be_cfg_controls,
							ARRAY_SIZE(vx_be_cfg_controls));
		if (err)
			dev_warn(dev, "no se pudo añadir controles de backend: %d\n",
				 err);
	}
	return ret;
}

static const struct of_device_id snd_sm8250_dt_match[] = {
	{ .compatible = "fairphone,fp4-sndcard", .data = "sm7225" },
	{ .compatible = "fairphone,fp5-sndcard", .data = "qcm6490" },
	{ .compatible = "qcom,qrb4210-rb2-sndcard", .data = "sm4250" },
	{ .compatible = "qcom,qrb5165-rb5-sndcard", .data = "sm8250" },
	{ .compatible = "qcom,sm8250-sndcard", .data = "sm8250" },
	{}
};

MODULE_DEVICE_TABLE(of, snd_sm8250_dt_match);

static struct platform_driver snd_sm8250_driver = {
	.probe  = sm8250_platform_probe,
	.driver = {
		.name = "snd-sm8250",
		.of_match_table = snd_sm8250_dt_match,
	},
};
module_platform_driver(snd_sm8250_driver);
MODULE_AUTHOR("Srinivas Kandagatla <srinivas.kandagatla@linaro.org");
MODULE_DESCRIPTION("SM8250 ASoC Machine Driver");
MODULE_LICENSE("GPL");
