// 議事録アプリの中継サーバー（Cloudflare Workers）。
//
// アプリの利用者はキーを持たず、「招待コード」だけでこのサーバーにつなぐ。
// サーバーが持ち主のキーを使って、Deepgram（文字起こし）と OpenRouter（要約・翻訳）に取り次ぐ。
//
// Cloudflare の「Variables and Secrets」に、次の値を保存しておく（コードには書かない）:
//   DEEPGRAM_API_KEY   … Deepgram のキー（Secret）
//   OPENROUTER_API_KEY … OpenRouter のキー（Secret）
//   INVITE_CODES       … 使ってよい招待コード。カンマ区切り（例: abc123,tanaka-7k2）（Secret）
//   SUMMARY_MODELS     … （省略可）有料の AI を使うときだけ入れる。カンマ区切りで、前から順に試す
//                        例: anthropic/claude-haiku-4.5,deepseek/deepseek-chat-v3.1
//                        入れなければ、無料の AI をアプリが選んで使う（お金はかからない）
//
// 使いすぎ防止（1つの招待コードが1日に使える回数）:
//   KV の「USAGE」をつなぐと、回数を数えて上限で止める。つながなければ上限なし。
//   LIMIT_TRANSCRIBE_PER_DAY … （省略可）文字起こしを始められる回数。既定 30
//   LIMIT_AI_PER_DAY         … （省略可）要約・翻訳で AI に頼める回数。既定 150
//                              （長い会議は分けて頼むので、1回の要約で数回〜十数回使う）
//   日付は日本時間で切り替わる。

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    try {
      if (url.pathname === '/' || url.pathname === '/health') {
        return json({ ok: true, name: 'gijiroku-server' });
      }
      const code = invitedCode(request, env);
      if (!code) {
        return json({ error: { message: '招待コードが違います。アプリの設定を確認してください。' } }, 401);
      }
      if (request.method === 'POST' && url.pathname === '/deepgram/token') {
        const over = await countUse(env, code, 'transcribe', limit(env.LIMIT_TRANSCRIBE_PER_DAY, 30));
        if (over) return over;
        return deepgramToken(env);
      }
      if (request.method === 'GET' && url.pathname === '/api/v1/models') {
        if (!paidModels(env)) {
          // 無料で使うとき: OpenRouter の一覧をそのまま返し、アプリが無料の AI を選ぶ。
          const res = await fetch('https://openrouter.ai/api/v1/models');
          return new Response(res.body, {
            status: res.status,
            headers: { 'content-type': 'application/json' },
          });
        }
        // 有料の AI を使うとき: 「サーバーにおまかせ」を1つだけ返す。
        return json({
          data: [{
            id: 'server',
            context_length: 200000,
            pricing: { prompt: '0', completion: '0' },
            architecture: { output_modalities: ['text'] },
          }],
        });
      }
      if (request.method === 'POST' && url.pathname === '/api/v1/chat/completions') {
        const over = await countUse(env, code, 'ai', limit(env.LIMIT_AI_PER_DAY, 150));
        if (over) return over;
        return chat(request, env, code);
      }
      return json({ error: { message: 'Not found' } }, 404);
    } catch (e) {
      return json({ error: { message: `サーバーでエラーが起きました: ${e}` } }, 500);
    }
  },
};

function limit(value, fallback) {
  const n = parseInt(value, 10);
  return Number.isFinite(n) && n > 0 ? n : fallback;
}

/**
 * 招待コードごとに、今日（日本時間）使った回数を1つ増やす。
 * 上限を超えていたら、断る答えを返す。KV（USAGE）がつながっていなければ数えない。
 */
async function countUse(env, code, kind, max) {
  if (!env.USAGE) return null;
  const day = new Date(Date.now() + 9 * 3600 * 1000).toISOString().slice(0, 10);
  const key = `${day}:${kind}:${code}`;
  const used = parseInt((await env.USAGE.get(key)) || '0', 10);
  if (used >= max) {
    const what = kind === 'transcribe' ? '文字起こし' : '要約・翻訳';
    return json({
      error: {
        code: 'daily_limit',
        message: `今日の${what}の利用回数の上限（${max}回）に達しました。明日またお使いください。`,
      },
    }, 429);
  }
  // 2日たったら自動で消える。
  await env.USAGE.put(key, String(used + 1), { expirationTtl: 2 * 24 * 3600 });
  return null;
}

/** 有料の AI を使う設定なら、その一覧。無料で使うなら null。 */
function paidModels(env) {
  const list = (env.SUMMARY_MODELS || '').split(',').map((s) => s.trim()).filter(Boolean);
  return list.length ? list : null;
}

function json(body, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'content-type': 'application/json; charset=utf-8' },
  });
}

/** Authorization: Bearer <招待コード> が登録済みのコードなら、そのコードを返す。 */
function invitedCode(request, env) {
  const header = request.headers.get('authorization') || '';
  const code = header.replace(/^Bearer\s+/i, '').trim();
  if (!code) return null;
  const allowed = (env.INVITE_CODES || '').split(',').map((s) => s.trim()).filter(Boolean);
  return allowed.includes(code) ? code : null;
}

/** 文字起こし用に、10分だけ使える Deepgram の合い鍵を作って渡す。 */
async function deepgramToken(env) {
  if (!env.DEEPGRAM_API_KEY) {
    return json({ error: { message: 'サーバーに Deepgram のキーが保存されていません。' } }, 500);
  }
  const res = await fetch('https://api.deepgram.com/v1/auth/grant', {
    method: 'POST',
    headers: {
      authorization: `Token ${env.DEEPGRAM_API_KEY.trim()}`,
      'content-type': 'application/json',
    },
    body: JSON.stringify({ ttl_seconds: 600 }),
  });
  const body = await res.text();
  if (!res.ok) {
    return json({ error: { message: `Deepgram の合い鍵を作れませんでした（${res.status}）: ${body.slice(0, 200)}` } }, 502);
  }
  const data = JSON.parse(body);
  return json({ access_token: data.access_token, expires_in: data.expires_in });
}

/** 要約・翻訳: アプリから届いた依頼を、持ち主のキーで OpenRouter に渡し、答えをそのまま返す。 */
async function chat(request, env, code) {
  if (!env.OPENROUTER_API_KEY) {
    return json({ error: { message: 'サーバーに OpenRouter のキーが保存されていません。' } }, 500);
  }
  const body = await request.json();
  const models = paidModels(env);
  if (models) {
    delete body.model;
    body.models = models.slice(0, 3); // 1つ目が使えなければ、OpenRouter が次を自動で試す
  } else if (typeof body.model !== 'string' || !body.model.endsWith(':free')) {
    // 無料で使う設定なのに有料の AI が指定されたら断る（知らないうちにお金がかからないように）。
    return json({ error: { message: 'サーバーは無料の AI だけを使う設定です。' } }, 400);
  }
  body.max_tokens = Math.min(Number(body.max_tokens) || 4000, 16000);
  body.user = code; // 使いすぎを OpenRouter の画面で確かめられるよう、コードごとに記録する
  const res = await fetch('https://openrouter.ai/api/v1/chat/completions', {
    method: 'POST',
    headers: {
      authorization: `Bearer ${env.OPENROUTER_API_KEY}`,
      'content-type': 'application/json',
      'x-title': 'Gijiroku',
    },
    body: JSON.stringify(body),
  });
  return new Response(res.body, {
    status: res.status,
    headers: { 'content-type': res.headers.get('content-type') || 'application/json' },
  });
}
