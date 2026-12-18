#!/usr/bin/env node
'use strict';
// Fake `claude` for headless tests: speaks the stream-json protocol on stdin/stdout.

const fs = require('fs');

function out(obj) {
  process.stdout.write(JSON.stringify(obj) + '\n');
}

let buffer = '';
let pendingTool = null;
let sessionId = process.env.FAKE_SESSION_ID || '11111111-2222-3333-4444-555555555555';

function handleUser(content) {
  let text = '';
  const blocks = [];
  if (typeof content === 'string') text = content;
  else if (Array.isArray(content)) {
    for (const b of content) {
      if (b.type === 'text') text += b.text;
      if (b.type === 'image') blocks.push(b);
    }
  }
  // Record the invocation for assertions.
  if (process.env.FAKE_ARGS_FILE) {
    fs.appendFileSync(
      process.env.FAKE_ARGS_FILE,
      JSON.stringify({ args: process.argv.slice(2), cwd: process.cwd(), text, envKey: process.env.ANTHROPIC_API_KEY || '' }) + '\n'
    );
  }
  if (text === '/compact') {
    out({ type: 'system', subtype: 'compact_boundary', compact_metadata: { pre_tokens: 120000, post_tokens: 20000 } });
    out({ type: 'result', subtype: 'success', is_error: false, modelUsage: { 'deepseek-flash[1m]': { inputTokens: 100, cacheReadInputTokens: 200, outputTokens: 50, contextWindow: 1000000 } } });
    return;
  }
  out({ type: 'system', subtype: 'init', session_id: sessionId, slash_commands: ['compact', 'clear', 'context', 'init', 'review'] });
  const mid = 'msg_' + Date.now() + '_' + Math.random().toString(36).slice(2, 6);
  out({
    type: 'assistant',
    message: {
      id: mid,
      content: [
        { type: 'thinking', thinking: 'Let me think about this.' },
        { type: 'text', text: 'Working on: ' + text.slice(0, 40) },
      ],
      usage: { input_tokens: 1000, cache_read_input_tokens: 500, cache_creation_input_tokens: 0 },
    },
  });

  if (text.includes('ASK_QUESTION')) {
    const rid = 'req_q_' + Math.random().toString(36).slice(2, 8);
    pendingTool = { rid, kind: 'question' };
    out({
      type: 'control_request',
      request_id: rid,
      request: {
        subtype: 'can_use_tool',
        tool_name: 'AskUserQuestion',
        input: {
          questions: [
            {
              question: 'Which direction?',
              header: 'Direction',
              multiSelect: false,
              options: [
                { label: 'Alpha', description: 'first way' },
                { label: 'Beta', description: 'second way' },
              ],
            },
          ],
        },
      },
    });
    return;
  }

  if (text.includes('USE_TOOL')) {
    const rid = 'req_' + Math.random().toString(36).slice(2, 8);
    pendingTool = { rid, tid: 'toolu_' + Math.random().toString(36).slice(2, 8) };
    out({
      type: 'assistant',
      message: {
        id: mid + '_t',
        content: [
          {
            type: 'tool_use',
            id: pendingTool.tid,
            name: 'Bash',
            input: { command: 'echo hi', description: 'run echo' },
          },
        ],
      },
    });
    out({
      type: 'control_request',
      request_id: rid,
      request: {
        subtype: 'can_use_tool',
        tool_name: 'Bash',
        input: { command: 'echo hi', description: 'run echo' },
        permission_suggestions: [],
      },
    });
    return;
  }

  if (text.includes('SLOW')) {
    setTimeout(() => {
      if (text.includes('ERROR_RESULT')) {
        out({ type: 'result', subtype: 'success', is_error: true, result: 'boom happened', modelUsage: msgUsage() });
      } else {
        finish(msgUsage(), text.slice(0, 30));
      }
    }, 150);
    return;
  }

  if (text.includes('BG_START')) {
    const tid = 'toolu_bg_' + Math.random().toString(36).slice(2, 6);
    out({
      type: 'assistant',
      message: {
        id: mid + '_bg',
        content: [
          {
            type: 'tool_use',
            id: tid,
            name: 'Bash',
            input: { command: 'sleep 100', description: 'background job', run_in_background: true },
          },
        ],
      },
    });
    out({
      type: 'user',
      message: {
        content: [
          {
            type: 'tool_result',
            tool_use_id: tid,
            content:
              'Command running in background with ID: bg123. Output is being written to: C:\\tmp\\bg123.output. You will be notified when it completes. If it is still running after 30m in the background, it will be terminated.',
          },
        ],
      },
    });
    out({
      type: 'assistant',
      message: { id: mid + '_bg2', content: [{ type: 'text', text: 'Started in background.' }] },
    });
    finish(msgUsage());
    return;
  }

  if (text.includes('ERROR_RESULT')) {
    out({ type: 'result', subtype: 'success', is_error: true, result: 'boom happened', modelUsage: msgUsage() });
    return;
  }

  finish(msgUsage(), text.slice(0, 30));
}

function msgUsage() {
  return {
    'deepseek-flash[1m]': {
      inputTokens: 1000000,
      cacheReadInputTokens: 2000000,
      outputTokens: 500000,
      contextWindow: 1000000,
    },
  };
}

function finish(mu, echo) {
  if (echo) {
    out({ type: 'assistant', message: { id: 'msg_final_' + Math.random().toString(36).slice(2, 6), content: [{ type: 'text', text: 'Done.' }] } });
  }
  out({ type: 'result', subtype: 'success', is_error: false, modelUsage: mu });
}

process.stdin.setEncoding('utf8');
process.stdin.on('data', (chunk) => {
  buffer += chunk;
  let idx;
  while ((idx = buffer.indexOf('\n')) >= 0) {
    const line = buffer.slice(0, idx).trim();
    buffer = buffer.slice(idx + 1);
    if (!line) continue;
    let o;
    try {
      o = JSON.parse(line);
    } catch {
      continue;
    }
    if (o.type === 'user') {
      handleUser(o.message && o.message.content);
    } else if (o.type === 'control_response' && pendingTool) {
      const respId = o.response && o.response.request_id;
      if (respId !== pendingTool.rid) continue;
      const p = pendingTool;
      pendingTool = null;
      if (p.kind === 'question') {
        const ans = o.response && o.response.response && o.response.response.updatedInput && o.response.response.updatedInput.answers;
        out({ type: 'assistant', message: { id: 'msg_ans_' + Date.now(), content: [{ type: 'text', text: 'You chose ' + JSON.stringify(ans || {}) }] } });
        finish(msgUsage());
      } else {
        const allowed = o.response && o.response.response && o.response.response.behavior === 'allow';
        out({
          type: 'user',
          message: {
            content: [
              { type: 'tool_result', tool_use_id: p.tid, content: allowed ? 'hi\n' : 'denied', is_error: !allowed },
            ],
          },
        });
        out({ type: 'assistant', message: { id: 'msg_after_' + Date.now(), content: [{ type: 'text', text: allowed ? 'Command ran.' : 'Understood, not running it.' }] } });
        finish(msgUsage());
      }
    } else if (o.type === 'control_request') {
      if (o.request && o.request.subtype === 'interrupt') {
      }
      if (o.request && o.request.subtype === 'stop_task') {
        const taskId = String(o.request.task_id || '');
        out({ type: 'control_response', response: { subtype: 'success', request_id: o.request_id, response: { task_id: taskId, stopped: true } } });
        out({
          type: 'user',
          message: {
            content: `<task-notification>\n<task-id>${taskId}</task-id>\n<status>killed</status>\n<summary>Stopped by the owner</summary>\n</task-notification>`,
          },
        });
      }
      if (o.request && o.request.subtype === 'set_permission_mode' && process.env.FAKE_ARGS_FILE) {
        fs.appendFileSync(process.env.FAKE_ARGS_FILE, JSON.stringify({ set_permission_mode: o.request.mode }) + '\n');
      }
    }
  }
});

// Keep alive until stdin closes like the real CLI.
process.stdin.on('end', () => process.exit(0));
