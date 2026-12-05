//! The decisions of the worker pool, with no threads, locks or I/O.
//!
//! [`PoolState`] is the shared state of a multicore run. Each method is one
//! event: it changes the state, gives the caller its answer, and gives the
//! [`Effect`]s that the pool in `workers.rs` runs after it. So the choice of
//! a job, what a finished step changes, and whether worker 0 may wait for a
//! message are functions that a test is able to call and play again.

use std::{
    collections::{HashMap, VecDeque},
    sync::Arc,
};

/// The id of a published record. The first is 1, so 0 is free to say "no
/// record" to the guest.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub(super) struct RecordId(pub(super) u64);

/// The serial of a task in the scheduler of worker 0.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub(super) struct Serial(pub(super) i64);

/// The place of a task in the instance of its worker.
pub(super) type Slot = i32;

pub(super) type ShareKey = (i64, i64, i64);

/// A group (0) or Root (1) that a worker closed: (key id, kind).
pub(super) type Close = (i64, i32);

/// A published record: its bytes, and the worker its tokens bind it to.
#[derive(Debug, PartialEq)]
struct Record {
    bytes: Vec<u8>,
    affinity: Option<usize>,
}

/// A task that a worker other than 0 claimed.
#[derive(Debug, PartialEq)]
struct Away {
    worker: usize,
    /// Its place on that worker, from its first step on.
    slot: Option<Slot>,
    /// Its last message ends it.
    ended: bool,
    /// Messages to worker 0 not yet taken (at most one outstanding step).
    messages: VecDeque<Vec<u8>>,
}

/// The records that worker 0 started as tasks away from it, with their
/// task serials. The two maps are one fact, kept by `insert` and `remove`
/// only.
#[derive(Debug, Default, PartialEq)]
struct Adopted {
    serials: HashMap<RecordId, Serial>,
    records: HashMap<Serial, RecordId>,
}

impl Adopted {
    fn insert(&mut self, id: RecordId, serial: Serial) {
        if let Some(old) = self.serials.insert(id, serial) {
            self.records.remove(&old);
        }
        self.records.insert(serial, id);
    }

    fn remove(&mut self, id: RecordId) {
        if let Some(serial) = self.serials.remove(&id) {
            self.records.remove(&serial);
        }
    }

    fn serial(&self, id: RecordId) -> Option<Serial> {
        self.serials.get(&id).copied()
    }

    fn record(&self, serial: Serial) -> Option<RecordId> {
        self.records.get(&serial).copied()
    }

    fn is_empty(&self) -> bool {
        self.serials.is_empty()
    }
}

/// What the pool does after an event, in this order.
#[derive(Debug, PartialEq)]
pub(super) enum Effect {
    /// Start the epoch ticker if it is not running.
    Ticker,
    /// Wake worker w for a job, an answer, a close or the end.
    Wake(usize),
    /// Wake every worker other than 0.
    WakeAll,
    /// Wake worker 0 if it waits for a message (`mc_wait`).
    Notify,
}

/// What a publish gives.
#[derive(Debug, PartialEq)]
pub(super) struct Published {
    /// The new record, if one was made.
    pub(super) id: Option<RecordId>,
    /// A worker (1 or more) whose thread is to be started. It is started
    /// while the state is still locked, so a shutdown always joins it.
    pub(super) spawn: Option<usize>,
    pub(super) effects: Vec<Effect>,
}

impl Published {
    fn none() -> Self {
        Self {
            id: None,
            spawn: None,
            effects: Vec::new(),
        }
    }
}

/// A job for a worker other than 0.
#[derive(Debug, PartialEq)]
pub(super) enum Job {
    /// Run a claimed record to its first step.
    Begin(RecordId, Vec<u8>),
    /// Give a started task the answer to its step.
    Resume(RecordId, Slot, Vec<u8>),
    /// Close the mirrors of groups and Roots that another worker closed.
    Close(Vec<Close>),
}

/// What a worker does next.
#[derive(Debug, PartialEq)]
pub(super) enum Next {
    /// The run ended or stopped.
    Exit,
    /// No job: wait for a wake, or for a request of a task here.
    Idle,
    Run(Job),
}

/// A step of a task on a worker: where it is, whether it ended, and its
/// message to worker 0.
#[derive(Debug, PartialEq)]
pub(super) struct Step {
    pub(super) slot: Slot,
    pub(super) ended: bool,
    pub(super) message: Vec<u8>,
}

/// What a shutdown leaves, for the trace.
#[derive(Debug, PartialEq)]
pub(super) struct Summary {
    pub(super) workers: usize,
    pub(super) published: u64,
    pub(super) started: Vec<u64>,
    pub(super) ran: Vec<u64>,
}

#[derive(Debug, PartialEq)]
pub(super) struct PoolState {
    /// The workers other than 0 that the pool may start.
    remote: usize,
    /// Records that no one has claimed yet, in the order they came.
    queue: VecDeque<(RecordId, Record)>,
    away: HashMap<RecordId, Away>,
    adopted: Adopted,
    /// Records adopted by worker 0 with a message waiting.
    inbox: VecDeque<RecordId>,
    /// The message worker 0 took last (`mc_message`).
    current: Option<Vec<u8>>,
    /// Answers for each worker: (record, bytes).
    answers: Vec<VecDeque<(RecordId, Vec<u8>)>>,
    /// Closed groups and Roots for each worker to close in its mirrors.
    closes: Vec<Vec<Close>>,
    next: u64,
    /// Workers other than 0 whose threads were started.
    spawned: usize,
    shutdown: bool,
    /// A worker was not able to start.
    broken: bool,
    /// The first stop of the run.
    stop: Option<String>,
    /// Steps run per worker: index 0 is worker 0.
    ran: Vec<u64>,
    /// Tasks started per worker.
    started: Vec<u64>,
    /// Tasks a worker holds now.
    live: Vec<usize>,
    published: u64,
    shares: HashMap<ShareKey, Arc<Vec<u8>>>,
}

impl PoolState {
    /// The state of a pool of `workers` workers, worker 0 included.
    pub(super) fn new(workers: usize) -> Self {
        let workers = workers.max(1);
        Self {
            remote: workers - 1,
            queue: VecDeque::new(),
            away: HashMap::new(),
            adopted: Adopted::default(),
            inbox: VecDeque::new(),
            current: None,
            answers: (0..workers).map(|_| VecDeque::new()).collect(),
            closes: vec![Vec::new(); workers],
            next: 1,
            spawned: 0,
            shutdown: false,
            broken: false,
            stop: None,
            ran: vec![0; workers],
            started: vec![0; workers],
            live: vec![0; workers],
            published: 0,
            shares: HashMap::new(),
        }
    }

    /// Workers that hold no task now (also those still starting).
    fn empty(&self) -> usize {
        (1..=self.spawned).filter(|w| self.live[*w] == 0).count()
    }

    pub(super) fn is_shut_down(&self) -> bool {
        self.shutdown
    }

    pub(super) fn stop(&self) -> Option<&str> {
        self.stop.as_deref()
    }

    /// Worker 0 publishes the record of a new task. No record is made after
    /// the end, after a stop, when a worker did not start, or for a record
    /// that holds tokens of worker 0 (those never reach a record).
    pub(super) fn publish(&mut self, bytes: Vec<u8>, affinity: Option<usize>) -> Published {
        if self.broken || self.shutdown || self.stop.is_some() || affinity == Some(0) {
            return Published::none();
        }
        let id = RecordId(self.next);
        self.next += 1;
        self.published += 1;
        self.queue.push_back((id, Record { bytes, affinity }));
        // A new worker when every worker holds tasks (Go starts a spinning M
        // when no P is idle).
        let spawn = (self.empty() < self.queue.len() && self.spawned < self.remote).then(|| {
            self.spawned += 1;
            self.spawned
        });
        Published {
            id: Some(id),
            spawn,
            effects: vec![Effect::Ticker, Effect::WakeAll],
        }
    }

    /// Whether the maker runs its own record. It does when no worker has
    /// claimed it, no worker's token binds it elsewhere, and no other worker
    /// is free for it (Go's runnext stays with its P only when no P spins).
    pub(super) fn claim(&mut self, id: RecordId) -> bool {
        let free = self.empty();
        let queued = self
            .queue
            .iter()
            .position(|(queued, _)| *queued == id)
            .and_then(|at| Some((at, self.queue.get(at)?.1.affinity)));
        match queued {
            Some((at, None)) if free == 0 => {
                self.queue.remove(at);
                self.started[0] += 1;
                true
            }
            Some(_) => false,
            None => !self.away.contains_key(&id),
        }
    }

    /// Worker 0 starts the task of a record that it did not claim: from now
    /// on its messages are delivered, the first of them at once.
    pub(super) fn adopt(&mut self, id: RecordId, serial: Serial) {
        self.adopted.insert(id, serial);
        if self
            .away
            .get(&id)
            .is_some_and(|away| !away.messages.is_empty())
        {
            self.inbox.push_back(id);
        }
    }

    /// Worker 0 takes the next message: the serial of its task, or `None`.
    /// The record of an ended task goes with its last message.
    pub(super) fn inbox(&mut self) -> Result<Option<Serial>, String> {
        if let Some(stop) = &self.stop {
            return Err(stop.clone());
        }
        let Some(id) = self.inbox.pop_front() else {
            return Ok(None);
        };
        let away = self.away.get_mut(&id).expect("an inbox record is away");
        let message = away
            .messages
            .pop_front()
            .expect("an inbox record has a message");
        let serial = self.adopted.serial(id).expect("an inbox record is adopted");
        if !away.messages.is_empty() {
            self.inbox.push_back(id);
        } else if away.ended {
            self.away.remove(&id);
            self.adopted.remove(id);
        }
        self.current = Some(message);
        Ok(Some(serial))
    }

    /// The message that `inbox` took last.
    pub(super) fn message(&mut self) -> Option<Vec<u8>> {
        self.current.take()
    }

    /// Whether a task away from worker 0 is still able to send it a
    /// message: one is waiting, or an adopted task has not ended. Worker 0
    /// then waits in place of a deadlock. It does not say whether that task
    /// computes or waits for an event; the scheduler of `i/task` knows that
    /// from the state of the task (`remote_busy`).
    pub(super) fn pending(&self) -> Result<bool, String> {
        if let Some(stop) = &self.stop {
            return Err(stop.clone());
        }
        Ok(!self.inbox.is_empty() || !self.adopted.is_empty())
    }

    /// Whether worker 0 waits (a short time) for a message.
    pub(super) fn must_wait(&self) -> bool {
        self.inbox.is_empty() && self.stop.is_none()
    }

    /// Worker 0 answers the step of a task on another worker.
    pub(super) fn send(&mut self, serial: Serial, bytes: Vec<u8>) -> Result<Vec<Effect>, String> {
        let not_away = || format!("mc_send to task {}, which is not away", serial.0);
        let id = self.adopted.record(serial).ok_or_else(not_away)?;
        let worker = self.away.get(&id).ok_or_else(not_away)?.worker;
        self.answers[worker].push_back((id, bytes));
        Ok(vec![Effect::Wake(worker)])
    }

    /// A worker closed a group or Root it made. Every other worker that ran
    /// a task may hold a mirror of it with requests of its tasks in it.
    pub(super) fn closed(&mut self, close: Close) -> Vec<Effect> {
        let mut effects = Vec::new();
        if self.published == 0 {
            return effects;
        }
        for worker in 1..=self.spawned {
            if self.started[worker] > 0 {
                self.closes[worker].push(close);
                effects.push(Effect::Wake(worker));
            }
        }
        effects
    }

    pub(super) fn share_put(&mut self, key: ShareKey, bytes: Vec<u8>) {
        self.shares.insert(key, Arc::new(bytes));
    }

    pub(super) fn share_drop(&mut self, key: ShareKey) {
        self.shares.remove(&key);
    }

    pub(super) fn share_get(&self, key: ShareKey) -> Option<Arc<Vec<u8>>> {
        self.shares.get(&key).cloned()
    }

    /// A task stopped: the first stop of the run is the one it keeps, and
    /// the one this gives back.
    pub(super) fn stopped(&mut self, message: String) -> (String, Vec<Effect>) {
        let first = self.stop.get_or_insert(message).clone();
        (first, vec![Effect::Notify])
    }

    /// A worker failed. After the end its failure is only an effect of the
    /// end, so it is not a stop.
    pub(super) fn failed(&mut self, message: String) -> Vec<Effect> {
        if self.shutdown {
            return Vec::new();
        }
        self.stopped(message).1
    }

    /// A worker was not able to start: the maker keeps every record it can
    /// claim.
    pub(super) fn broken(&mut self) {
        self.broken = true;
    }

    /// The end of the run; `None` when it already ended.
    pub(super) fn shut_down(&mut self) -> Option<Summary> {
        if self.shutdown {
            return None;
        }
        self.shutdown = true;
        Some(Summary {
            workers: self.remote + 1,
            published: self.published,
            started: self.started.clone(),
            ran: self.ran.clone(),
        })
    }

    /// The next job of worker `worker`: closes first, then answers to its
    /// tasks, then the first record it may take.
    pub(super) fn next_job(&mut self, worker: usize) -> Next {
        if self.shutdown || self.stop.is_some() {
            return Next::Exit;
        }
        if !self.closes[worker].is_empty() {
            return Next::Run(Job::Close(std::mem::take(&mut self.closes[worker])));
        }
        if let Some((id, bytes)) = self.answers[worker].pop_front() {
            let slot = self
                .away
                .get(&id)
                .and_then(|away| away.slot)
                .expect("a task with an answer has a slot");
            return Next::Run(Job::Resume(id, slot, bytes));
        }
        // A worker that holds tasks leaves new ones to idle workers (tokio
        // and Go hand work to idle Ps first).
        let takes_any = self.live[worker] == 0 || self.empty() == 0;
        let Some((id, record)) = self
            .queue
            .iter()
            .position(|(_, record)| match record.affinity {
                Some(bound) => bound == worker,
                None => takes_any,
            })
            .and_then(|at| self.queue.remove(at))
        else {
            return Next::Idle;
        };
        self.away.insert(
            id,
            Away {
                worker,
                slot: None,
                ended: false,
                messages: VecDeque::new(),
            },
        );
        self.started[worker] += 1;
        self.live[worker] += 1;
        Next::Run(Job::Begin(id, record.bytes))
    }

    /// A task on worker `worker` ran to its next step.
    pub(super) fn stepped(&mut self, worker: usize, id: RecordId, step: Step) -> Vec<Effect> {
        self.ran[worker] += 1;
        let away = self.away.get_mut(&id).expect("a running task is away");
        away.slot = Some(step.slot);
        away.ended = step.ended;
        if step.ended {
            self.live[worker] -= 1;
        }
        self.deliver(id, step.message);
        vec![Effect::Notify]
    }

    /// Requests of tasks on a worker settled: their `Woken` messages.
    pub(super) fn woken(&mut self, messages: Vec<(RecordId, Vec<u8>)>) -> Vec<Effect> {
        for (id, message) in messages {
            self.deliver(id, message);
        }
        vec![Effect::Notify]
    }

    /// A message of a task away goes in the inbox when worker 0 adopted the
    /// task and it was not already there; else it waits in the task.
    fn deliver(&mut self, id: RecordId, message: Vec<u8>) {
        let away = self
            .away
            .get_mut(&id)
            .expect("a task with a message is away");
        away.messages.push_back(message);
        if away.messages.len() == 1 && self.adopted.serial(id).is_some() {
            self.inbox.push_back(id);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn step(slot: Slot, ended: bool, message: &[u8]) -> Step {
        Step {
            slot,
            ended,
            message: message.to_vec(),
        }
    }

    /// A pool of `workers` workers with one record published per entry of
    /// `affinities`; the threads of the workers are taken as started.
    fn pool(workers: usize, affinities: &[Option<usize>]) -> (PoolState, Vec<RecordId>) {
        let mut state = PoolState::new(workers);
        let ids = affinities
            .iter()
            .map(|affinity| state.publish(vec![1], *affinity).id.expect("a record"))
            .collect();
        (state, ids)
    }

    fn begun(next: Next) -> RecordId {
        match next {
            Next::Run(Job::Begin(id, _)) => id,
            other => panic!("not a begin: {other:?}"),
        }
    }

    #[test]
    fn publish_starts_a_worker_only_when_every_worker_holds_tasks() {
        let mut state = PoolState::new(3);
        let first = state.publish(vec![1], None);
        assert_eq!(first.id, Some(RecordId(1)));
        assert_eq!(first.spawn, Some(1));
        assert_eq!(first.effects, [Effect::Ticker, Effect::WakeAll]);
        // Worker 1 is free for one record; a second one needs worker 2.
        assert_eq!(state.publish(vec![2], None).spawn, Some(2));
        // No worker is left to start.
        let third = state.publish(vec![3], None);
        assert_eq!((third.id, third.spawn), (Some(RecordId(3)), None));
    }

    #[test]
    fn no_record_after_a_stop_an_end_or_for_tokens_of_worker_0() {
        let mut state = PoolState::new(2);
        assert_eq!(state.publish(vec![], Some(0)), Published::none());
        state.stopped("panic: x".into());
        assert_eq!(state.publish(vec![], None), Published::none());
        let mut state = PoolState::new(2);
        state.shut_down();
        assert_eq!(state.publish(vec![], None), Published::none());
        let mut state = PoolState::new(2);
        state.broken();
        assert_eq!(state.publish(vec![], None), Published::none());
    }

    #[test]
    fn a_worker_takes_closes_then_answers_then_records() {
        let (mut state, ids) = pool(2, &[None, None]);
        let first = begun(state.next_job(1));
        assert_eq!(first, ids[0]);
        state.adopt(first, Serial(7));
        state.stepped(1, first, step(3, false, b"step"));
        assert_eq!(state.inbox(), Ok(Some(Serial(7))));
        state.send(Serial(7), b"answer".to_vec()).unwrap();
        state.closed((42, 0));
        assert_eq!(state.next_job(1), Next::Run(Job::Close(vec![(42, 0)])));
        assert_eq!(
            state.next_job(1),
            Next::Run(Job::Resume(first, 3, b"answer".to_vec()))
        );
        // Worker 1 holds a task, but no other worker is free.
        assert_eq!(begun(state.next_job(1)), ids[1]);
        assert_eq!(state.next_job(1), Next::Idle);
    }

    #[test]
    fn a_worker_that_holds_a_task_leaves_new_records_to_a_free_worker() {
        let (mut state, ids) = pool(3, &[None, None]);
        assert_eq!(begun(state.next_job(1)), ids[0]);
        // Worker 2 is started and holds nothing, so worker 1 leaves it the
        // second record.
        assert_eq!(state.next_job(1), Next::Idle);
        assert_eq!(begun(state.next_job(2)), ids[1]);
    }

    #[test]
    fn a_record_bound_to_a_worker_goes_only_to_that_worker() {
        let (mut state, ids) = pool(3, &[Some(2)]);
        assert_eq!(state.next_job(1), Next::Idle);
        assert!(!state.claim(ids[0]), "the maker ran a bound record");
        assert_eq!(begun(state.next_job(2)), ids[0]);
    }

    #[test]
    fn the_maker_runs_its_record_only_when_no_worker_is_free() {
        let (mut state, ids) = pool(2, &[None, None]);
        // Worker 1 is free for the first record.
        assert!(!state.claim(ids[0]));
        assert_eq!(begun(state.next_job(1)), ids[0]);
        // A record a worker holds stays there.
        assert!(!state.claim(ids[0]));
        // Worker 1 holds a task, and no other worker is free.
        assert!(state.claim(ids[1]));
        assert_eq!(state.next_job(1), Next::Idle);
        // A record that ended and went away is the maker's to run.
        state.adopt(ids[0], Serial(1));
        state.stepped(1, ids[0], step(0, true, b"exit"));
        assert_eq!(state.inbox(), Ok(Some(Serial(1))));
        assert!(state.claim(ids[0]));
    }

    #[test]
    fn a_step_before_the_adoption_is_given_at_the_adoption() {
        // Worker 1 may run a record to its first step before worker 0
        // adopts it. The message waits in the task, so worker 0 does not
        // wait for a message that it already has.
        let (mut state, ids) = pool(2, &[None]);
        let id = begun(state.next_job(1));
        state.stepped(1, id, step(0, false, b"first"));
        assert_eq!(state.inbox(), Ok(None));
        state.adopt(id, Serial(5));
        assert_eq!(state.inbox(), Ok(Some(Serial(5))));
        assert_eq!(state.message(), Some(b"first".to_vec()));
        assert_eq!(ids, [id]);
    }

    #[test]
    fn messages_of_a_task_come_in_order_and_the_last_one_ends_it() {
        let (mut state, ids) = pool(2, &[None]);
        let id = ids[0];
        state.adopt(id, Serial(9));
        begun(state.next_job(1));
        state.stepped(1, id, step(4, false, b"step"));
        state.woken(vec![(id, b"woken".to_vec())]);
        state.send(Serial(9), b"answer".to_vec()).unwrap();
        assert_eq!(
            state.next_job(1),
            Next::Run(Job::Resume(id, 4, b"answer".to_vec()))
        );
        state.stepped(1, id, step(4, true, b"exit"));
        let mut taken = Vec::new();
        while let Some(serial) = state.inbox().unwrap() {
            assert_eq!(serial, Serial(9));
            taken.push(state.message().unwrap());
        }
        assert_eq!(
            taken,
            [b"step".to_vec(), b"woken".to_vec(), b"exit".to_vec()]
        );
        // The task is gone with its last message.
        assert_eq!(state.pending(), Ok(false));
        assert!(state.send(Serial(9), Vec::new()).is_err());
    }

    /// 686283493: with two workers, the entry run waited on itself. The
    /// pool's half of that rule: worker 0 is told to wait only while a
    /// task away may still send it a message, and no longer than that.
    #[test]
    fn two_workers_do_not_keep_worker_0_waiting_after_their_tasks_end() {
        let (mut state, ids) = pool(3, &[None, None]);
        assert_eq!(state.pending(), Ok(false));
        let a = begun(state.next_job(1));
        let b = begun(state.next_job(2));
        state.adopt(a, Serial(1));
        state.adopt(b, Serial(2));
        // Both tasks compute: worker 0 waits for them.
        assert_eq!(state.pending(), Ok(true));
        state.stepped(1, a, step(0, true, b"a"));
        state.stepped(2, b, step(0, true, b"b"));
        assert!(!state.must_wait());
        assert_eq!(state.inbox(), Ok(Some(Serial(1))));
        assert_eq!(state.pending(), Ok(true));
        assert_eq!(state.inbox(), Ok(Some(Serial(2))));
        // Every task away ended and its messages are taken.
        assert_eq!(state.pending(), Ok(false));
        assert!(state.must_wait());
        assert_eq!(ids, [a, b]);
    }

    /// A task whose final waits for an event that never comes, on another
    /// worker (B1). The pool sees only that the task is adopted and has
    /// not ended, the same as a task that computes; so `pending` alone may
    /// not be taken as progress, and the scheduler asks the state of the
    /// task (`remote_busy`, 686283493). Here that fact is fixed, so a change
    /// to it is seen.
    #[test]
    fn a_task_parked_on_another_worker_is_pending_and_sends_nothing() {
        let (mut state, ids) = pool(3, &[None]);
        let id = begun(state.next_job(1));
        state.adopt(id, Serial(3));
        state.stepped(1, id, step(0, false, b"wait for an event"));
        assert_eq!(state.inbox(), Ok(Some(Serial(3))));
        // The task is parked: no answer, no message.
        assert_eq!(state.inbox(), Ok(None));
        assert_eq!(state.pending(), Ok(true));
        assert!(state.must_wait());
        assert_eq!(state.next_job(1), Next::Idle);
        assert_eq!(state.next_job(2), Next::Idle);
        assert_eq!(ids, [id]);
    }

    /// 088f7d685: with several workers, a stop sometimes came out as "the
    /// resource context has ended", the fallout of the first stop on
    /// another worker. The first stop is the one the run keeps, and after
    /// it no worker takes a job and worker 0 gets it from every call.
    #[test]
    fn the_first_stop_stays_when_other_workers_fail_after_it() {
        let (mut state, ids) = pool(3, &[None, None, None]);
        begun(state.next_job(1));
        begun(state.next_job(2));
        assert_eq!(
            state.failed("panic: task: join of a cancelled task".into()),
            [Effect::Notify]
        );
        let (first, _) = state.stopped("the resource context has ended".into());
        assert_eq!(first, "panic: task: join of a cancelled task");
        state.failed("the resource context has ended".into());
        assert_eq!(state.stop(), Some("panic: task: join of a cancelled task"));
        assert_eq!(state.inbox(), Err(first.clone()));
        assert_eq!(state.pending(), Err(first));
        assert!(!state.must_wait());
        assert_eq!(state.next_job(1), Next::Exit);
        assert_eq!(state.next_job(2), Next::Exit);
        assert_eq!(state.publish(vec![], None), Published::none());
        assert_eq!(ids.len(), 3);
    }

    #[test]
    fn a_failure_after_the_end_is_not_a_stop() {
        let mut state = PoolState::new(2);
        assert!(state.shut_down().is_some());
        assert_eq!(state.shut_down(), None);
        assert_eq!(state.failed("the run ended".into()), Vec::new());
        assert_eq!(state.stop(), None);
        assert_eq!(state.next_job(1), Next::Exit);
    }

    #[test]
    fn a_close_goes_only_to_workers_that_ran_a_task() {
        let mut state = PoolState::new(3);
        assert_eq!(state.closed((1, 0)), Vec::new());
        state.publish(vec![], None);
        state.publish(vec![], None);
        begun(state.next_job(2));
        assert_eq!(state.closed((1, 1)), [Effect::Wake(2)]);
        assert_eq!(
            state.next_job(1),
            Next::Run(Job::Begin(RecordId(2), vec![]))
        );
        assert_eq!(state.next_job(2), Next::Run(Job::Close(vec![(1, 1)])));
    }

    #[test]
    fn an_answer_to_a_task_that_is_not_away_is_an_error() {
        let (mut state, ids) = pool(2, &[None]);
        assert!(state.send(Serial(1), Vec::new()).is_err());
        // Adopted, but no worker has it yet.
        state.adopt(ids[0], Serial(1));
        assert!(state.send(Serial(1), Vec::new()).is_err());
        begun(state.next_job(1));
        assert_eq!(state.send(Serial(1), Vec::new()), Ok(vec![Effect::Wake(1)]));
    }

    /// The same events give the same state.
    #[test]
    fn playing_the_events_again_gives_the_same_state() {
        let play = || {
            let (mut state, ids) = pool(4, &[None, Some(3), None, None]);
            for worker in 1..=3 {
                state.next_job(worker);
            }
            state.adopt(ids[0], Serial(1));
            state.adopt(ids[1], Serial(2));
            state.claim(ids[3]);
            state.stepped(1, ids[0], step(0, false, b"x"));
            state.stepped(3, ids[1], step(1, true, b"y"));
            state.inbox().unwrap();
            state.closed((5, 0));
            state.share_put((1, 2, 3), b"shared".to_vec());
            state
        };
        assert_eq!(play(), play());
    }
}
