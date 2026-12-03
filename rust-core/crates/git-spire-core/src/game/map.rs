use std::collections::{HashMap, HashSet, VecDeque};

use serde::{Deserialize, Serialize};

use crate::game::content::EncounterDef;
use crate::game::engine::SplitMix64;

pub const SPIRE_LANES: [&str; 4] = ["lane/safe", "lane/main", "lane/hotfix", "lane/risk"];
pub const SPIRE_LAYERS: u32 = 9;

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SpireMapNode {
    pub id: String,
    /// 1-based layer (`1` = FL.01 bottom starter, `9` = FL.09 top Boss).
    pub layer: u32,
    /// 0-based horizontal lane (`0..=3`).
    pub lane: u32,
    /// `"battle" | "elite" | "campfire" | "event" | "shop" | "boss"`
    pub kind: String,
    pub encounter_id: String,
    pub title: String,
    #[serde(default)]
    pub subtitle: String,
    pub parents: Vec<String>,
    pub children: Vec<String>,
    /// Mirror of `children` for UI convenience.
    #[serde(default)]
    pub next_ids: Vec<String>,
    pub visited: bool,
    pub reachable: bool,
    /// `"cleared" | "current" | "reachable" | "locked"`
    #[serde(default = "default_locked")]
    pub status: String,
    #[serde(default)]
    pub threat_summary: String,
    #[serde(default)]
    pub commands: Vec<String>,
    #[serde(default)]
    pub par_turns: u32,
    /// Normalized layout coordinates matching `docs/git-spire-map-v3.svg` (bottom -> top).
    pub x_norm: f32,
    pub y_norm: f32,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct SpireMap {
    pub act: u32,
    pub title: String,
    pub seed: u64,
    pub lanes: Vec<String>,
    pub total_layers: u32,
    pub nodes: Vec<SpireMapNode>,
}

impl SpireMap {
    /// Generates a deterministic 4-lane × 9-layer branching Spire DAG for `act` (`1..=3`) using an
    /// act-isolated SplitMix64 sub-seed so gameplay RNG in Act N never perturbs Act N+1's map.
    ///
    /// Enforces roguelike map invariants:
    /// - `FL.01`: 3 reachable starter battle nodes across distinct lanes.
    /// - `FL.02..=FL.07`: branching mix of normal battles, elites (only `>= FL.04`), campfires,
    ///   events, and shops with zero consecutive elite->elite edges and no orphan nodes.
    /// - `FL.08`: guaranteed pre-Boss campfire nodes on every converging path.
    /// - `FL.09`: single centered Act Boss node reachable from every `FL.01` node.
    pub fn generate(act: u32, seed: u64, encounters: &[EncounterDef]) -> Self {
        let act_clamped = act.clamp(1, 3);
        let sub_seed = derive_act_map_seed(seed, act_clamped);
        let mut rng = SplitMix64::new(sub_seed);

        let (normals, elites, bosses) = partition_encounters_for_act(act_clamped, encounters);

        // 1. Choose active lanes for each layer 1..=9.
        let mut layer_lanes: Vec<Vec<u32>> = Vec::with_capacity(SPIRE_LAYERS as usize);

        // Layer 1 (FL.01): 3 starter battle lanes.
        let l1_omit = rng.next_usize_inclusive(3) as u32;
        let l1: Vec<u32> = (0..4).filter(|&l| l != l1_omit).collect();
        layer_lanes.push(l1);

        // Layers 2..=7: 3 or 4 lanes per layer for rich branching.
        for _layer in 2..=7 {
            let count = if rng.next_usize_inclusive(2) == 0 { 4 } else { 3 };
            if count == 4 {
                layer_lanes.push(vec![0, 1, 2, 3]);
            } else {
                let omit = rng.next_usize_inclusive(3) as u32;
                layer_lanes.push((0..4).filter(|&l| l != omit).collect());
            }
        }

        // Layer 8 (FL.08): 2 converging campfire lanes (1, 2) so all branches meet cleanly before Boss.
        layer_lanes.push(vec![1, 2]);

        // Layer 9 (FL.09): single centered Boss node.
        layer_lanes.push(vec![1]);

        // 2. Create skeleton nodes with deterministic IDs & normalized coordinates.
        let mut nodes: Vec<SpireMapNode> = Vec::new();
        let mut layer_node_indices: Vec<Vec<usize>> = Vec::with_capacity(SPIRE_LAYERS as usize);

        for (layer_zero, lanes) in layer_lanes.iter().enumerate() {
            let layer = (layer_zero + 1) as u32;
            let mut idxs = Vec::with_capacity(lanes.len());
            for &lane in lanes {
                let is_boss = layer == SPIRE_LAYERS;
                let id = if is_boss {
                    format!("a{act_clamped}_l9_boss")
                } else {
                    format!("a{act_clamped}_l{layer}_n{lane}")
                };
                let x_norm = if is_boss {
                    0.50
                } else {
                    match lane {
                        0 => 0.17,
                        1 => 0.39,
                        2 => 0.61,
                        _ => 0.83,
                    }
                };
                // Bottom (FL.01) near 0.90 -> Top (FL.09 BOSS) near 0.10.
                let y_norm = 0.90 - ((layer - 1) as f32) * (0.80 / (SPIRE_LAYERS - 1) as f32);

                let idx = nodes.len();
                nodes.push(SpireMapNode {
                    id,
                    layer,
                    lane,
                    kind: if is_boss {
                        "boss".to_string()
                    } else if layer == 1 {
                        "battle".to_string()
                    } else if layer == 8 {
                        "campfire".to_string()
                    } else {
                        "battle".to_string()
                    },
                    encounter_id: String::new(),
                    title: String::new(),
                    subtitle: String::new(),
                    parents: Vec::new(),
                    children: Vec::new(),
                    next_ids: Vec::new(),
                    visited: false,
                    reachable: layer == 1,
                    status: if layer == 1 {
                        "reachable".to_string()
                    } else {
                        "locked".to_string()
                    },
                    threat_summary: String::new(),
                    commands: Vec::new(),
                    par_turns: 0,
                    x_norm,
                    y_norm,
                });
                idxs.push(idx);
            }
            layer_node_indices.push(idxs);
        }

        // 3. Wire edges cleanly from layer L -> L+1 (no crossing edges, zero orphans, full reachability).
        for layer_zero in 0..(SPIRE_LAYERS as usize - 1) {
            let cur_idxs = &layer_node_indices[layer_zero];
            let next_idxs = &layer_node_indices[layer_zero + 1];

            // For FL.08 -> FL.09 BOSS, every FL.08 campfire connects directly to BOSS.
            if layer_zero + 2 == SPIRE_LAYERS as usize {
                let boss_idx = next_idxs[0];
                let boss_id = nodes[boss_idx].id.clone();
                for &c_idx in cur_idxs {
                    let c_id = nodes[c_idx].id.clone();
                    add_edge(&mut nodes, c_idx, boss_idx, &c_id, &boss_id);
                }
                continue;
            }

            // Connect each current node to its nearest lane node in next layer.
            let mut max_connected_next_pos = 0usize;
            for (pos_cur, &c_idx) in cur_idxs.iter().enumerate() {
                let c_lane = nodes[c_idx].lane;
                let mut best_pos = 0usize;
                let mut best_dist = u32::MAX;
                for (pos_next, &n_idx) in next_idxs.iter().enumerate() {
                    let n_lane = nodes[n_idx].lane;
                    let dist = c_lane.abs_diff(n_lane);
                    if dist < best_dist {
                        best_dist = dist;
                        best_pos = pos_next;
                    }
                }
                // Keep monotonic order to prevent ugly X-crossings between lanes.
                if best_pos < max_connected_next_pos && pos_cur > 0 {
                    best_pos = max_connected_next_pos;
                }
                max_connected_next_pos = best_pos;

                let n_idx = next_idxs[best_pos];
                let c_id = nodes[c_idx].id.clone();
                let n_id = nodes[n_idx].id.clone();
                add_edge(&mut nodes, c_idx, n_idx, &c_id, &n_id);

                // Optional extra branch to adjacent next-layer node if lane diff <= 1 and won't cross.
                if best_pos + 1 < next_idxs.len() {
                    let alt_idx = next_idxs[best_pos + 1];
                    let alt_lane = nodes[alt_idx].lane;
                    let next_cur_lane = cur_idxs
                        .get(pos_cur + 1)
                        .map(|&idx| nodes[idx].lane)
                        .unwrap_or(99);
                    if c_lane.abs_diff(alt_lane) <= 1
                        && alt_lane <= next_cur_lane
                        && rng.next_usize_inclusive(2) == 0
                    {
                        let alt_id = nodes[alt_idx].id.clone();
                        add_edge(&mut nodes, c_idx, alt_idx, &c_id, &alt_id);
                    }
                }
            }

            // Ensure every next-layer node has at least one parent (connect to nearest current lane).
            for &n_idx in next_idxs {
                if !nodes[n_idx].parents.is_empty() {
                    continue;
                }
                let n_lane = nodes[n_idx].lane;
                let mut best_c = cur_idxs[0];
                let mut best_dist = u32::MAX;
                for &c_idx in cur_idxs {
                    let d = nodes[c_idx].lane.abs_diff(n_lane);
                    if d < best_dist {
                        best_dist = d;
                        best_c = c_idx;
                    }
                }
                let c_id = nodes[best_c].id.clone();
                let n_id = nodes[n_idx].id.clone();
                add_edge(&mut nodes, best_c, n_idx, &c_id, &n_id);
            }
        }

        // 4. Assign node kinds for mid-layers 2..=7 respecting anti-clump rules.
        let id_to_idx: HashMap<String, usize> = nodes
            .iter()
            .enumerate()
            .map(|(i, n)| (n.id.clone(), i))
            .collect();

        for (layer_zero, idxs) in layer_node_indices.iter().enumerate().take(7).skip(1) {
            let layer = (layer_zero + 1) as u32;
            for (slot, &idx) in idxs.iter().enumerate() {
                let parent_kinds: Vec<String> = nodes[idx]
                    .parents
                    .iter()
                    .filter_map(|pid| id_to_idx.get(pid).map(|&pi| nodes[pi].kind.clone()))
                    .collect();

                let parent_has_elite = parent_kinds.iter().any(|k| k == "elite");
                let parent_has_shop = parent_kinds.iter().any(|k| k == "shop");
                let parent_has_campfire = parent_kinds.iter().any(|k| k == "campfire");

                let kind = match layer {
                    2 => {
                        if slot == idxs.len() - 1 {
                            "event"
                        } else {
                            "battle"
                        }
                    }
                    3 => match rng.next_usize_inclusive(9) {
                        0..=4 => "battle",
                        5..=7 => "event",
                        _ => {
                            if !parent_has_shop {
                                "shop"
                            } else {
                                "battle"
                            }
                        }
                    },
                    4 => match rng.next_usize_inclusive(9) {
                        0..=3 => "battle",
                        4..=5 if !parent_has_elite => "elite",
                        6..=7 => "event",
                        _ if !parent_has_shop => "shop",
                        _ => "battle",
                    },
                    5 => match rng.next_usize_inclusive(9) {
                        0..=2 => "battle",
                        3..=4 if !parent_has_campfire => "campfire",
                        5..=6 if !parent_has_elite => "elite",
                        7 => "event",
                        _ if !parent_has_shop => "shop",
                        _ => "battle",
                    },
                    6 => match rng.next_usize_inclusive(9) {
                        0..=3 => "battle",
                        4..=5 if !parent_has_elite => "elite",
                        6..=7 if !parent_has_shop => "shop",
                        _ => "event",
                    },
                    7 => match rng.next_usize_inclusive(9) {
                        0..=4 => "battle",
                        5..=6 if !parent_has_elite => "elite",
                        7 if !parent_has_shop => "shop",
                        _ => "event",
                    },
                    _ => "battle",
                };
                nodes[idx].kind = kind.to_string();
            }
        }

        // Guarantee at least one elite (layer 5 or 6), one shop (layer 4 or 6), one event (layer 3 or 4),
        // and one mid campfire (layer 5) while strictly preserving no consecutive elites.
        ensure_kind_present(&mut nodes, &layer_node_indices[4], &id_to_idx, "elite", true);
        ensure_kind_present(&mut nodes, &layer_node_indices[3], &id_to_idx, "shop", false);
        ensure_kind_present(&mut nodes, &layer_node_indices[2], &id_to_idx, "event", false);
        ensure_kind_present(
            &mut nodes,
            &layer_node_indices[4],
            &id_to_idx,
            "campfire",
            false,
        );

        // Final anti-clump pass: enforce strictly zero elite -> elite edges anywhere in the DAG.
        for i in 0..nodes.len() {
            if nodes[i].kind == "elite" {
                let parent_elite = nodes[i].parents.iter().any(|pid| {
                    id_to_idx
                        .get(pid)
                        .is_some_and(|&pi| nodes[pi].kind == "elite")
                });
                if parent_elite {
                    nodes[i].kind = "battle".to_string();
                }
            }
        }

        // 5. Assign real encounters & rich node metadata deterministically.
        let mut normal_pool: Vec<&EncounterDef> = normals;
        let mut elite_pool: Vec<&EncounterDef> = elites;
        let mut boss_pool: Vec<&EncounterDef> = bosses;

        // Keep FL.01 focused on introductory encounters (low floor numbers) while shuffling rest.
        normal_pool.sort_by(|a, b| {
            a.meta
                .floor
                .cmp(&b.meta.floor)
                .then_with(|| a.meta.id.cmp(&b.meta.id))
        });
        elite_pool.sort_by(|a, b| a.meta.id.cmp(&b.meta.id));
        boss_pool.sort_by(|a, b| a.meta.id.cmp(&b.meta.id));

        let mut normal_cursor = 0usize;
        let mut elite_cursor = 0usize;

        for node in &mut nodes {
            match node.kind.as_str() {
                "battle" => {
                    if let Some(enc) = pick_from_pool(&normal_pool, &mut normal_cursor, node.layer) {
                        populate_encounter_node(node, enc);
                    } else {
                        node.encounter_id = "act2_hotfix_beast".to_string();
                        node.title = "常规事故战".to_string();
                        node.subtitle = format!("FL.{:02} BATTLE", node.layer);
                        node.par_turns = 4;
                    }
                }
                "elite" => {
                    let enc_opt = if !elite_pool.is_empty() {
                        let e = elite_pool[elite_cursor % elite_pool.len()];
                        elite_cursor += 1;
                        Some(e)
                    } else {
                        pick_from_pool(&normal_pool, &mut normal_cursor, node.layer)
                    };
                    if let Some(enc) = enc_opt {
                        populate_encounter_node(node, enc);
                    } else {
                        node.encounter_id = "act2_hotfix_beast".to_string();
                        node.title = "精英线上救火".to_string();
                        node.subtitle = format!("FL.{:02} ELITE", node.layer);
                        node.par_turns = 4;
                    }
                }
                "boss" => {
                    let enc_opt = boss_pool
                        .first()
                        .copied()
                        .or_else(|| elite_pool.first().copied())
                        .or_else(|| normal_pool.last().copied());
                    if let Some(enc) = enc_opt {
                        populate_encounter_node(node, enc);
                    } else {
                        node.encounter_id = "act2_hotfix_beast".to_string();
                        node.title = format!("ACT.{act_clamped:02} BOSS");
                        node.subtitle = "FL.09 BOSS".to_string();
                        node.par_turns = 5;
                    }
                }
                "campfire" => {
                    node.title = if node.layer == 8 {
                        "战前整备 · 篝火".to_string()
                    } else {
                        "篝火 · 卡牌升级+".to_string()
                    };
                    node.subtitle = format!("FL.{:02} FORGE", node.layer);
                    node.threat_summary =
                        "升级一张 Git 卡牌至 + 高阶形态、移除冗余卡牌，或休整恢复 +20 仓库稳定度。"
                            .to_string();
                    node.commands = vec![
                        "upgrade +".to_string(),
                        "trim deck".to_string(),
                        "+20 HP".to_string(),
                    ];
                }
                "shop" => {
                    node.title = "遗物配置商店".to_string();
                    node.subtitle = format!("FL.{:02} SHOP", node.layer);
                    node.threat_summary =
                        "消耗配置代币采购高阶 Git 指令卡、工程遗物或精简冗余指令。".to_string();
                    node.commands = vec![
                        "buy card".to_string(),
                        "buy relic".to_string(),
                        "remove card".to_string(),
                    ];
                }
                "event" => {
                    node.title = "技术抉择事件".to_string();
                    node.subtitle = format!("FL.{:02} EVENT", node.layer);
                    node.threat_summary =
                        "遭遇未知工程事件：在稳定度、代币、遗物与卡组构筑间做出权衡。".to_string();
                    node.commands = vec!["inspect".to_string(), "decide".to_string()];
                }
                _ => {}
            }
        }

        let mut map = Self {
            act: act_clamped,
            title: act_title(act_clamped).to_string(),
            seed,
            lanes: SPIRE_LANES.iter().map(|s| (*s).to_string()).collect(),
            total_layers: SPIRE_LAYERS,
            nodes,
        };
        map.recompute_reachability(None);
        map
    }

    /// Recomputes `reachable` and `status` (`"cleared" | "current" | "reachable" | "locked"`)
    /// for every node based on `head_node_id` and `visited` flags.
    pub fn recompute_reachability(&mut self, head_node_id: Option<&str>) {
        let reachable_set: HashSet<String> = match head_node_id {
            None => self
                .nodes
                .iter()
                .filter(|n| n.layer == 1)
                .map(|n| n.id.clone())
                .collect(),
            Some(head_id) => self
                .nodes
                .iter()
                .find(|n| n.id == head_id)
                .map(|n| n.children.iter().cloned().collect())
                .unwrap_or_default(),
        };

        for node in &mut self.nodes {
            node.next_ids = node.children.clone();
            if head_node_id == Some(node.id.as_str()) {
                node.visited = true;
                node.reachable = false;
                node.status = "current".to_string();
            } else if node.visited {
                node.reachable = false;
                node.status = "cleared".to_string();
            } else if reachable_set.contains(&node.id) {
                node.reachable = true;
                node.status = "reachable".to_string();
            } else {
                node.reachable = false;
                node.status = "locked".to_string();
            }
        }
    }

    pub fn find_node(&self, node_id: &str) -> Option<&SpireMapNode> {
        self.nodes.iter().find(|n| n.id == node_id)
    }

    pub fn find_node_mut(&mut self, node_id: &str) -> Option<&mut SpireMapNode> {
        self.nodes.iter_mut().find(|n| n.id == node_id)
    }

    /// Validates roguelike map acceptance invariants:
    /// 1. Every FL.01 node can reach FL.09 BOSS via directed edges.
    /// 2. Zero elite -> elite edges.
    /// 3. Every path to BOSS passes through at least one FL.08 campfire.
    pub fn verify_invariants(&self) -> Result<(), String> {
        let map_by_id: HashMap<&str, &SpireMapNode> =
            self.nodes.iter().map(|n| (n.id.as_str(), n)).collect();

        let boss = self
            .nodes
            .iter()
            .find(|n| n.kind == "boss" && n.layer == SPIRE_LAYERS)
            .ok_or_else(|| "missing FL.09 boss node".to_string())?;

        // Check FL.08 campfires.
        let fl8_nodes: Vec<&SpireMapNode> = self.nodes.iter().filter(|n| n.layer == 8).collect();
        if fl8_nodes.is_empty() || !fl8_nodes.iter().all(|n| n.kind == "campfire") {
            return Err("FL.08 must consist of guaranteed campfire nodes".to_string());
        }

        // Check no consecutive elite -> elite edges.
        for node in &self.nodes {
            if node.kind == "elite" {
                for child_id in &node.children {
                    if let Some(child) = map_by_id.get(child_id.as_str())
                        && child.kind == "elite"
                    {
                        return Err(format!(
                            "consecutive elite edge detected: {} -> {}",
                            node.id, child.id
                        ));
                    }
                }
            }
        }

        // Check every FL.01 node reaches BOSS.
        let fl1_nodes: Vec<&SpireMapNode> = self.nodes.iter().filter(|n| n.layer == 1).collect();
        if fl1_nodes.is_empty() {
            return Err("no FL.01 starter nodes".to_string());
        }
        for start in fl1_nodes {
            let mut visited: HashSet<&str> = HashSet::new();
            let mut queue: VecDeque<&str> = VecDeque::new();
            visited.insert(start.id.as_str());
            queue.push_back(start.id.as_str());
            let mut reached_boss = false;
            while let Some(cur) = queue.pop_front() {
                if cur == boss.id.as_str() {
                    reached_boss = true;
                    break;
                }
                if let Some(node) = map_by_id.get(cur) {
                    for ch in &node.children {
                        if visited.insert(ch.as_str()) {
                            queue.push_back(ch.as_str());
                        }
                    }
                }
            }
            if !reached_boss {
                return Err(format!("FL.01 node {} cannot reach boss {}", start.id, boss.id));
            }
        }

        Ok(())
    }
}

pub fn act_title(act: u32) -> &'static str {
    match act {
        1 => "单兵废墟 · 三区掌控",
        2 => "分叉高塔 · 协作与重写",
        3 => "深渊内核 · 排障与底层",
        _ => "单兵废墟 · 三区掌控",
    }
}

fn derive_act_map_seed(run_seed: u64, act: u32) -> u64 {
    let mut mix = SplitMix64::new(
        run_seed ^ (act as u64).wrapping_mul(0x9E37_79B9_7F4A_7C15) ^ 0x51A7_C0DE_1234_5678,
    );
    mix.next_u64()
}

fn add_edge(
    nodes: &mut [SpireMapNode],
    parent_idx: usize,
    child_idx: usize,
    parent_id: &str,
    child_id: &str,
) {
    if !nodes[parent_idx].children.iter().any(|id| id == child_id) {
        nodes[parent_idx].children.push(child_id.to_string());
        nodes[parent_idx].next_ids.push(child_id.to_string());
    }
    if !nodes[child_idx].parents.iter().any(|id| id == parent_id) {
        nodes[child_idx].parents.push(parent_id.to_string());
    }
}

fn ensure_kind_present(
    nodes: &mut [SpireMapNode],
    layer_idxs: &[usize],
    id_to_idx: &HashMap<String, usize>,
    target_kind: &str,
    check_no_adjacent_elite: bool,
) {
    if nodes.iter().any(|n| n.layer >= 2 && n.layer <= 7 && n.kind == target_kind) {
        return;
    }
    for &idx in layer_idxs {
        if nodes[idx].kind != "battle" {
            continue;
        }
        if check_no_adjacent_elite {
            let parent_elite = nodes[idx].parents.iter().any(|pid| {
                id_to_idx
                    .get(pid)
                    .is_some_and(|&pi| nodes[pi].kind == "elite")
            });
            let child_elite = nodes[idx].children.iter().any(|cid| {
                id_to_idx
                    .get(cid)
                    .is_some_and(|&ci| nodes[ci].kind == "elite")
            });
            if parent_elite || child_elite {
                continue;
            }
        }
        nodes[idx].kind = target_kind.to_string();
        return;
    }
}

fn partition_encounters_for_act(
    act: u32,
    encounters: &[EncounterDef],
) -> (
    Vec<&EncounterDef>,
    Vec<&EncounterDef>,
    Vec<&EncounterDef>,
) {
    let mut normals = Vec::new();
    let mut elites = Vec::new();
    let mut bosses = Vec::new();

    for enc in encounters {
        if enc.meta.act != act {
            continue;
        }
        match enc.meta.kind.as_str() {
            "boss" => bosses.push(enc),
            "elite" => elites.push(enc),
            _ => normals.push(enc),
        }
    }

    // Graceful fallback for Act 2 / Act 3 when full Act 2/3 encounter packs are not yet authored.
    // Never pull Act 0 tutorial/sandbox encounters into Spire campaign maps.
    if normals.is_empty() {
        for enc in encounters {
            if enc.meta.act >= 1 && enc.meta.kind == "normal" {
                normals.push(enc);
            }
        }
        if normals.is_empty() {
            normals.extend(encounters.iter().filter(|e| e.meta.act >= 1));
        }
    }
    if elites.is_empty() {
        for enc in encounters {
            if enc.meta.act >= 1 && enc.meta.kind == "elite" {
                elites.push(enc);
            }
        }
        if elites.is_empty() {
            elites.extend(normals.iter().copied());
        }
    }
    if bosses.is_empty() {
        for enc in encounters {
            if enc.meta.act >= 1 && enc.meta.kind == "boss" {
                bosses.push(enc);
            }
        }
        if bosses.is_empty() {
            bosses.extend(elites.iter().copied());
        }
    }

    (normals, elites, bosses)
}

fn pick_from_pool<'a>(
    pool: &[&'a EncounterDef],
    cursor: &mut usize,
    layer: u32,
) -> Option<&'a EncounterDef> {
    if pool.is_empty() {
        return None;
    }
    // Prefer encounters whose authored `floor` matches the current layer while cycling cleanly.
    if layer == 1 {
        let floor1_candidates: Vec<&EncounterDef> =
            pool.iter().copied().filter(|e| e.meta.floor == 1).collect();
        if !floor1_candidates.is_empty() {
            let pick = floor1_candidates[*cursor % floor1_candidates.len()];
            *cursor += 1;
            return Some(pick);
        }
        let intro_candidates: Vec<&EncounterDef> =
            pool.iter().copied().filter(|e| e.meta.floor <= 2).collect();
        if !intro_candidates.is_empty() {
            let pick = intro_candidates[*cursor % intro_candidates.len()];
            *cursor += 1;
            return Some(pick);
        }
    } else if layer == 2 {
        let floor2_candidates: Vec<&EncounterDef> =
            pool.iter().copied().filter(|e| e.meta.floor == 2).collect();
        if !floor2_candidates.is_empty() {
            let pick = floor2_candidates[*cursor % floor2_candidates.len()];
            *cursor += 1;
            return Some(pick);
        }
    }
    let pick = pool[*cursor % pool.len()];
    *cursor += 1;
    Some(pick)
}

fn populate_encounter_node(node: &mut SpireMapNode, enc: &EncounterDef) {
    node.encounter_id = enc.meta.id.clone();
    node.title = enc.meta.title.clone();
    node.subtitle = format!(
        "FL.{:02} {} // PAR {} TURNS",
        node.layer,
        node.kind.to_ascii_uppercase(),
        enc.meta.par_turns
    );
    node.par_turns = enc.meta.par_turns;
    node.threat_summary = if !enc.meta.enemy_dialogue.is_empty() {
        enc.meta.enemy_dialogue.clone()
    } else if let Some(first_turn) = enc.enemy_turns.first() {
        first_turn.intent_desc.clone()
    } else {
        format!("遭遇敌方：{}", enc.meta.enemy_name)
    };
    node.commands = summarize_encounter_commands(enc);
}

fn summarize_encounter_commands(enc: &EncounterDef) -> Vec<String> {
    let mut cmds: Vec<String> = Vec::new();
    for card_id in &enc.meta.starter_deck {
        let label = match card_id.as_str() {
            "add_all" => "git add .",
            "add_patch" => "git add -p",
            "commit" => "git commit",
            "commit_amend" => "git commit --amend",
            "restore_wd" => "git restore",
            "restore_staged" => "git restore --staged",
            "rm_cached" => "git rm --cached",
            "switch_branch" => "git switch",
            "switch_create" => "git switch -c",
            "stash" => "git stash -u",
            "stash_pop" => "git stash pop",
            "fetch" => "git fetch",
            "rebase" => "git rebase",
            "merge" => "git merge",
            "cherry_pick" => "git cherry-pick",
            "reflog_eye" => "git reflog",
            "reset_soft" => "git reset --soft",
            "reset_mixed" => "git reset --mixed",
            "reset_hard" => "git reset --hard",
            "revert" => "git revert",
            "merge_squash" => "git merge --squash",
            "rebase_onto" => "git rebase --onto",
            "tag_release" => "git tag",
            "bisect_probe" => "git bisect",
            "blame_lens" => "git blame",
            "worktree_split" => "git worktree",
            "clean_sweep" => "git clean -fd",
            "cat_file_xray" => "git cat-file -p",
            "push_lease" => "git push --force-with-lease",
            _ => continue,
        };
        if !cmds.iter().any(|c| c == label) {
            cmds.push(label.to_string());
        }
        if cmds.len() >= 4 {
            break;
        }
    }
    cmds
}

fn default_locked() -> String {
    "locked".to_string()
}
