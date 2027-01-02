'use strict';
// A task's work in small parts. The agent proposes them, the owner starts each one (or lets
// Backroom go on while the check passes), and Backroom looks at the result itself.
// Mirrors TaskPlan.swift; reading a proposal is in blocks.js.
//
// A plan is a plain object, saved with its task and never changed in place:
//   parts      [{ title, files, done, effort, summary }]; empty files = the agent did not say;
//              summary = what it said it did when the part ended
//   state      'proposed' (waits for the owner to start the current part), 'working' or
//              'review' (the current part has ended and waits for the owner)
//   before     the files before the current part, as a git tree: what Undo goes back to
//   result     what Backroom found when the part ended:
//              { tree, files, added, deleted, outside, check: { command, ok, output }, stopped }
//   failures   the check failed this often in a row
//   explained  the agent was asked about files outside the plan
//   asked      Backroom sent the last message of this part and waits for the answer
//   undone     the current part was undone and starts again

const { ENGLISH } = require('./say');

const FRESH = { before: null, result: null, failures: 0, explained: false, asked: false, undone: false };

function newPlan(parts) {
  return { parts, current: 0, state: 'proposed', ...FRESH };
}

// A new proposal covers what is still to do; parts that were worked on stay as they are.
function propose(plan, next) {
  const kept = plan.state === 'proposed' ? plan.current : plan.current + 1;
  return { ...plan, ...FRESH, parts: [...plan.parts.slice(0, kept), ...next], current: kept, state: 'proposed' };
}

function begin(plan, index, tree) {
  // A part that runs again writes a new summary.
  const parts = plan.parts.map((p, i) => (i === index ? { ...p, summary: undefined } : p));
  return { ...plan, ...FRESH, parts, current: index, before: tree, state: 'working' };
}

const partOf = (plan) => plan.parts[plan.current] || null;
const isLast = (plan) => plan.current >= plan.parts.length - 1;

// What the owner has to look at before it goes on; null = it works, or everything is done. In words for
// the owner, and with `say` for Triage in their language.
function waitsFor(plan, say = ENGLISH) {
  const no = say(`Part ${plan.current + 1} of ${plan.parts.length}`, `第 ${plan.current + 1} 部分（共 ${plan.parts.length} 部分）`);
  if (plan.state === 'proposed') {
    return plan.current === 0 ? say('Its plan waits for you.', '它的计划在等用户看。') : no + say(' waits for you.', '在等用户开始。');
  }
  if (plan.state !== 'review') return null;
  if (plan.result && plan.result.stopped) return no + say(' stopped: ', '停下了：') + plan.result.stopped;
  return isLast(plan) ? null : no + say(' is finished, the next one waits for you.', '做完了，下一部分在等用户开始。');
}

const REGEX_CHARS = /[.+^${}()|\\]/g;

function glob(pattern) {
  const body = pattern.replace(REGEX_CHARS, '\\$&').replace(/\*/g, '[\\s\\S]*').replace(/\?/g, '[\\s\\S]');
  try {
    return new RegExp(`^${body.replace(/\[!/g, '[^')}$`);
  } catch {
    return /^(?!)/;
  }
}

// "src/app.js", "test/" and "docs/*.md" all count. `file` may be absolute.
function covers(part, file) {
  const fold = (s) => (process.platform === 'win32' ? s.toLowerCase() : s).replace(/\\/g, '/');
  const full = '/' + fold(file);
  if (!part.files.length) return true;
  return part.files.some((entry) => {
    const f = fold(entry).split('/').filter((x) => x && x !== '.' && x !== '**').join('/');
    return !f || full.endsWith('/' + f) || full.includes(`/${f}/`) || glob('*/' + f).test(full);
  });
}

// Why the owner has to agree before this file is changed; null = it belongs to the part.
function objection(plan, file) {
  const part = partOf(plan);
  if (!part || plan.state === 'review') return null;
  if (plan.state === 'proposed') return 'this part has not been started';
  return covers(part, file) ? null : 'not in the plan for this part';
}

// MARK: What the agent is told

// The message that starts a part.
function partMessage(plan, index, { agents, undone }, say = ENGLISH) {
  const p = plan.parts[index];
  const out = [say(`Part ${index + 1} of ${plan.parts.length}: ${p.title}`, `第 ${index + 1} 部分，共 ${plan.parts.length} 部分：${p.title}`)];
  if (undone) {
    out.push(say('The owner undid your last attempt at this part. The files are as they were before it.', '用户撤销了你上一次做的这一部分，文件已经回到那之前的样子。'));
  }
  if (p.files.length) out.push(say('Files: ', '文件：') + p.files.join(', '));
  if (p.done) out.push(say('Finished when: ', '怎样算做完：') + p.done);
  if (agents > 0) {
    out.push(
      say(
        'If this part is risky or over about 60 lines, let a reviewer sub-agent look at its diff with effort "high" before you end.',
        '如果这一部分有风险，或者改动超过 60 行左右，结束之前让 reviewer 子智能体看一遍 diff，effort 用 "high"。'
      )
    );
  }
  out.push(say('Do this part only, then stop.', '只做这一部分，做完就停。'));
  return out.join('\n');
}

// Asks the agent to look at its own work after a long stretch. `check` = what Backroom ran itself.
function checkpointMessage(check, say = ENGLISH) {
  if (say.chinese) {
    const seen = check
      ? `Backroom 运行了 ${check.command}：${check.ok ? '通过' : `没有通过\n\n${check.output.slice(-2000)}\n\n`}。`
      : '项目有检查命令就运行它，看真实的输出。';
    return (
      `这是 Backroom 的检查点，不是用户说的。读一遍你的 diff，和用户要求的对一对。${seen}` +
      '\n- 方向对，还没做完：用一行说做到哪了，然后继续。\n- 做完了：说做完了，然后停下。\n' +
      '- 偏了，或者拿不准方向：不要再改，用 AskUserQuestion 问用户。'
    );
  }
  const looked = check
    ? `Backroom ran ${check.command}: ${check.ok ? 'passed' : `failed\n\n${check.output.slice(-2000)}\n\n`}.`
    : "Run the project's check if there is one, and look at its real output.";
  return (
    `Checkpoint from Backroom, not from the owner. Read your diff and compare it with what the owner asked for. ${looked}` +
    '\n- On track but not finished: say in one line where you are, then go on.\n- Finished: say so and stop.\n' +
    '- Off track, or not sure about the direction: change nothing more, and ask the owner with AskUserQuestion.'
  );
}

function outsideMessage(files, say = ENGLISH) {
  return say(
    `You also changed files that are not in the plan for this part: ${files.join(', ')}. If the work needed that, say why in one line. If not, put them back. Then stop.`,
    `你还改了这一部分计划之外的文件：${files.join('、')}。如果确实需要，用一行说明原因；不需要就改回去。然后停下。`
  );
}

function fixMessage(check, say = ENGLISH) {
  const output = check.output.slice(-3000);
  return say(
    `The check failed: ${check.command}\n\n${output}\n\nFind the cause and fix it within this part, then stop. If it failed before your change too, say so and change nothing.`,
    `检查没有通过：${check.command}\n\n${output}\n\n找出原因，在这一部分里修好，然后停下。如果在你改动之前它就通不过，就说明这一点，什么都不要改。`
  );
}

module.exports = { newPlan, propose, begin, partOf, isLast, waitsFor, covers, objection, partMessage, checkpointMessage, outsideMessage, fixMessage };
