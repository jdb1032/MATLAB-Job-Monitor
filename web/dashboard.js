"use strict";

const jobsElement = document.getElementById("jobs");
const connection = document.getElementById("connection");
const notice = document.getElementById("notice");
const template = document.getElementById("job-template");
const dateFormat = new Intl.DateTimeFormat(undefined, {
  dateStyle: "medium",
  timeStyle: "short"
});
const timeFormat = new Intl.DateTimeFormat(undefined, { timeStyle: "medium" });
let displayedSnapshot;
let lastSync;
let elapsedFields = [];

function formatTime(value, format = dateFormat) {
  const millis = Date.parse(value);
  return Number.isFinite(millis) ? format.format(millis) : "—";
}

function elapsed(started, endMillis) {
  const seconds = Math.max(0, Math.floor((endMillis - Date.parse(started)) / 1000));
  if (!Number.isFinite(seconds)) return "—";
  const hours = Math.floor(seconds / 3600);
  const minutes = Math.floor(seconds / 60) % 60;
  const remainder = seconds % 60;
  return hours + "h " + String(minutes).padStart(2, "0") + "m " +
    String(remainder).padStart(2, "0") + "s";
}

function renderJob(job) {
  const card = template.content.firstElementChild.cloneNode(true);
  const field = name => card.querySelector('[data-field="' + name + '"]');
  card.dataset.jobId = job.id;
  field("name").textContent = job.name;
  field("state").textContent = job.state;
  field("state").dataset.state = job.state;
  field("stage").textContent = job.stage;
  field("started").textContent = formatTime(job.started_at);
  field("updated").textContent = formatTime(job.updated_at);
  field("output").textContent = job.output_folder || "—";

  const progress = job.progress;
  field("bar").hidden = !Number.isFinite(progress);
  if (Number.isFinite(progress)) field("bar").value = progress;
  field("progress").textContent = Number.isFinite(progress)
    ? Math.round(progress) + "%"
    : "Progress unavailable";

  const endValue = job.finished_at || job.eta_at;
  field("end-label").textContent = job.finished_at ? "Finished" : "Estimated completion";
  field("end-row").hidden = !endValue;
  field("end").textContent = formatTime(endValue);
  field("elapsed-label").textContent = job.exit_inferred ? "Elapsed at last report" : "Elapsed";
  elapsedFields.push({
    element: field("elapsed"),
    start: job.started_at,
    end: job.state === "Running" ? null : Date.parse(job.finished_at || job.updated_at)
  });

  const error = job.error || (job.process_check_unavailable
    ? "Windows could not verify whether MATLAB is still running." : "");
  field("error").hidden = !error;
  field("error").textContent = error;

  const logs = Array.isArray(job.logs) ? job.logs.slice().reverse() : [];
  for (const entry of logs) {
    const row = document.createElement("li");
    const time = document.createElement("time");
    time.dateTime = entry.time;
    time.textContent = formatTime(entry.time, timeFormat);
    const message = document.createElement("span");
    message.textContent = entry.message;
    row.append(time, message);
    field("logs").append(row);
  }
  if (!logs.length) {
    const row = document.createElement("li");
    row.textContent = "No log messages yet.";
    field("logs").append(row);
  }
  return card;
}

function render(jobs) {
  elapsedFields = [];
  if (!jobs.length) {
    const idle = document.createElement("section");
    idle.className = "empty";
    const title = document.createElement("h2");
    title.textContent = "Idle";
    const body = document.createElement("p");
    body.textContent = "Waiting for a tracked MATLAB job.";
    idle.append(title, body);
    jobsElement.replaceChildren(idle);
    return;
  }
  const logPositions = new Map(Array.from(
    jobsElement.querySelectorAll("[data-job-id]"),
    card => [card.dataset.jobId, card.querySelector('[data-field="logs"]').scrollTop]
  ));
  const cards = jobs.map(renderJob);
  jobsElement.replaceChildren(...cards);
  for (const card of cards) {
    card.querySelector('[data-field="logs"]').scrollTop = logPositions.get(card.dataset.jobId) || 0;
  }
}

async function refresh() {
  try {
    const response = await fetch("/api/jobs", {
      cache: "no-store",
      signal: AbortSignal.timeout(4500)
    });
    if (!response.ok) throw new Error("HTTP " + response.status);
    const { jobs, unreadable, server_time: serverTime } = await response.json();
    const nextSnapshot = JSON.stringify(jobs);
    if (nextSnapshot !== displayedSnapshot) {
      render(jobs);
      displayedSnapshot = nextSnapshot;
    }

    for (const field of elapsedFields) {
      field.element.textContent = elapsed(field.start, field.end ?? Date.parse(serverTime));
    }
    lastSync = formatTime(serverTime, timeFormat);
    notice.hidden = unreadable === 0;
    notice.textContent = unreadable + " status file(s) could not be read.";
    connection.dataset.online = "true";
    connection.textContent = "Connected · " + lastSync;
  } catch {
    connection.dataset.online = "false";
    connection.textContent = lastSync
      ? "Disconnected · last update " + lastSync
      : "Dashboard unavailable · reconnecting";
  } finally {
    setTimeout(refresh, 3000);
  }
}

refresh();
