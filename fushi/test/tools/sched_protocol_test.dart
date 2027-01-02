// tests-for-changes: fushi/tool/**

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:test/test.dart';

import '../../tool/test_flow/dist_plan.dart' show DistPlatform, DistToolchain;
import '../../tool/test_flow/heavy_budget.dart' show HeavyKind;
import '../../tool/sched/sched_launch.dart';
import '../../tool/sched/sched_model.dart';
import '../../tool/sched/sched_protocol.dart';
import '../../tool/sched/sched_work.dart';

/// The message table of every (protocol, generation) ever released. A
/// change to [kSchedMessageFields] must come with a new kSchedGeneration
/// (and kSchedProtocol when an older peer could no longer parse it) and a
/// new entry here; editing an existing entry is the mistake this catches.
final Map<String, String> _released = <String, String>{
  '1/1':
      'cancel:id;'
      'cancelLocal:id,task;'
      'failed:id,retiring,why;'
      'granted:env,id,slot,waitedMs;'
      'hello:distConfig,generation,pid,proto,purpose,token;'
      'hopeless:etaMs,id,waitedMs;'
      'jobDone:id,seq;'
      'jobEnded:etaMs,id,limitMs,reason,waitedMs,why;'
      'lease:bookMb,capMb,cwd,id,kind,label,light,runKey,via,waitMaxMs,'
      'worktreeExclusive,worktreeRoot;'
      'localDone:exitCode,id,peakMb,ranMs,task;'
      'more:avoid,id,seq,units;'
      'note:id,text;'
      'queued:ahead,etaMs,id,why;'
      'refuse:generation,proto,why;'
      'release:exitCode,id,peakMb,ranMs;'
      'remoteDone:exitCode,id,node,ranMs,task;'
      'remoteLine:id,line,task;'
      'remoteStarted:id,node,slot,task,units;'
      'retire:generation;'
      'retiring:pid;'
      'runLocal:env,id,slot,task,units;'
      'status:id;'
      'statusReply:id,lines;'
      'submit:cwd,flutterVersion,id,kind,label,light,localAllowed,'
      'localBookMb,localCapMb,maxRunMs,nodes,prepareKey,runKey,snapshot,'
      'units,waitMaxMs,work,worktreeExclusive,worktreeRoot;'
      'superseded:id;'
      'unplaceable:id,noNode,units,why;'
      'welcome:generation,hash,pid,proto,session',
  '1/2':
      'cancel:id;'
      'cancelLocal:id,task;'
      'failed:id,retiring,why;'
      'granted:env,id,slot,waitedMs;'
      'hello:distConfig,generation,pid,proto,purpose,token;'
      'hopeless:etaMs,id,waitedMs;'
      'jobDone:id,seq;'
      'jobEnded:etaMs,id,limitMs,reason,waitedMs,why;'
      'lease:bookMb,capMb,cwd,id,kind,label,light,runKey,via,waitMaxMs,'
      'worktreeExclusive,worktreeRoot;'
      'localDone:exitCode,id,peakMb,ranMs,task;'
      'more:avoid,id,seq,units;'
      'note:id,text;'
      'queued:ahead,etaMs,id,why;'
      'refuse:generation,proto,why;'
      'release:exitCode,id,peakMb,ranMs;'
      'remoteDone:exitCode,id,node,ranMs,task;'
      'remoteLine:id,line,task;'
      'remoteStarted:id,node,slot,task,units;'
      'retire:generation;'
      'retiring:pid;'
      'runLocal:env,id,slot,task,units;'
      'status:id;'
      'statusReply:id,lines;'
      'submit:cwd,flutterVersion,id,kind,label,light,localAllowed,'
      'localBookMb,localCapMb,maxRunMs,nodes,prepareKey,runKey,snapshot,'
      'units,waitMaxMs,work,worktreeExclusive,worktreeRoot;'
      'superseded:id;'
      'unplaceable:id,noNode,units,why;'
      'welcome:generation,hash,pid,proto,session',
  '1/3':
      'cancel:id;'
      'cancelLocal:id,task;'
      'failed:id,retiring,why;'
      'granted:env,id,slot,waitedMs;'
      'hello:distConfig,generation,pid,proto,purpose,token;'
      'hopeless:etaMs,id,waitedMs;'
      'jobDone:id,seq;'
      'jobEnded:etaMs,id,limitMs,reason,waitedMs,why;'
      'lease:bookMb,capMb,cwd,id,kind,label,light,runKey,via,waitMaxMs,'
      'worktreeExclusive,worktreeRoot;'
      'localDone:exitCode,id,peakMb,ranMs,task;'
      'more:avoid,id,seq,units;'
      'note:id,text;'
      'queued:ahead,etaMs,id,why;'
      'refuse:generation,proto,why;'
      'release:exitCode,id,peakMb,ranMs;'
      'remoteDone:exitCode,id,node,ranMs,task;'
      'remoteLine:id,line,task;'
      'remoteStarted:id,node,slot,task,units;'
      'retire:generation;'
      'retiring:pid;'
      'runLocal:env,id,slot,task,units;'
      'status:id;'
      'statusReply:id,lines;'
      'submit:cwd,flutterVersion,id,kind,label,light,localAllowed,'
      'localBookMb,localCapMb,maxRunMs,nodes,prepareKey,runKey,snapshot,'
      'units,waitMaxMs,work,worktreeExclusive,worktreeRoot;'
      'superseded:id;'
      'unplaceable:id,noNode,units,why;'
      'welcome:generation,hash,pid,proto,session',
  '1/4':
      'cancel:id;'
      'cancelLocal:id,task;'
      'failed:id,retiring,why;'
      'granted:env,id,slot,waitedMs;'
      'hello:distConfig,generation,pid,proto,purpose,token;'
      'hopeless:etaMs,id,waitedMs;'
      'jobDone:id,seq;'
      'jobEnded:etaMs,id,limitMs,reason,waitedMs,why;'
      'lease:bookMb,capMb,cwd,id,kind,label,light,runKey,via,waitMaxMs,'
      'worktreeExclusive,worktreeRoot;'
      'localDone:exitCode,id,peakMb,ranMs,task;'
      'more:avoid,id,seq,units;'
      'note:id,text;'
      'queued:ahead,etaMs,id,why;'
      'refuse:generation,proto,why;'
      'release:exitCode,id,peakMb,ranMs;'
      'remoteDone:exitCode,id,node,ranMs,task;'
      'remoteLine:id,line,task;'
      'remoteStarted:id,node,slot,task,units;'
      'retire:generation;'
      'retiring:pid;'
      'runLocal:env,id,slot,task,units;'
      'status:id;'
      'statusReply:id,lines;'
      'submit:cwd,flutterVersion,id,kind,label,light,localAllowed,'
      'localBookMb,localCapMb,maxRunMs,nodes,prepareKey,runKey,snapshot,'
      'units,waitMaxMs,work,worktreeExclusive,worktreeRoot;'
      'superseded:id;'
      'unplaceable:id,noNode,units,why;'
      'welcome:generation,hash,pid,proto,session',
  '1/5':
      'cancel:id;'
      'cancelLocal:id,task;'
      'failed:id,retiring,why;'
      'granted:env,id,slot,waitedMs;'
      'hello:distConfig,generation,pid,proto,purpose,token;'
      'hopeless:etaMs,id,waitedMs;'
      'jobDone:id,seq;'
      'jobEnded:etaMs,id,limitMs,reason,waitedMs,why;'
      'lease:bookMb,capMb,cwd,id,kind,label,light,runKey,via,waitMaxMs,'
      'worktreeExclusive,worktreeRoot;'
      'localDone:exitCode,id,peakMb,ranMs,task;'
      'more:avoid,id,seq,units;'
      'note:id,text;'
      'queued:ahead,etaMs,id,why;'
      'refuse:generation,proto,why;'
      'release:exitCode,id,peakMb,ranMs;'
      'remoteDone:exitCode,id,node,ranMs,task;'
      'remoteLine:id,line,task;'
      'remoteStarted:id,node,slot,task,units;'
      'retire:generation;'
      'retiring:pid;'
      'runLocal:env,id,slot,task,units;'
      'status:id;'
      'statusReply:id,lines;'
      'submit:cwd,flutterVersion,id,kind,label,light,localAllowed,'
      'localBookMb,localCapMb,maxRunMs,nodes,prepareKey,runKey,snapshot,'
      'units,waitMaxMs,work,worktreeExclusive,worktreeRoot;'
      'superseded:id;'
      'unplaceable:id,noNode,units,why;'
      'welcome:generation,hash,pid,proto,session',
  '1/6':
      'cancel:id;'
      'cancelLocal:id,task;'
      'failed:id,retiring,why;'
      'granted:env,id,slot,waitedMs;'
      'hello:distConfig,generation,pid,proto,purpose,token;'
      'hopeless:etaMs,id,waitedMs;'
      'jobDone:id,seq;'
      'jobEnded:etaMs,id,limitMs,reason,waitedMs,why;'
      'lease:bookMb,capMb,cwd,id,kind,label,light,runKey,via,waitMaxMs,'
      'worktreeExclusive,worktreeRoot;'
      'localDone:exitCode,id,peakMb,ranMs,task;'
      'more:avoid,id,seq,units;'
      'note:id,text;'
      'queued:ahead,etaMs,id,why;'
      'refuse:generation,proto,why;'
      'release:exitCode,id,peakMb,ranMs;'
      'remoteDone:exitCode,id,node,ranMs,task;'
      'remoteLine:id,line,task;'
      'remoteStarted:id,node,slot,task,units;'
      'retire:generation;'
      'retiring:pid;'
      'runLocal:env,id,slot,task,units;'
      'status:id;'
      'statusReply:id,lines;'
      'submit:cwd,flutterVersion,id,kind,label,light,localAllowed,'
      'localBookMb,localCapMb,maxRunMs,nodes,prepareKey,runKey,snapshot,'
      'units,waitMaxMs,work,worktreeExclusive,worktreeRoot;'
      'superseded:id;'
      'unplaceable:id,noNode,units,why;'
      'welcome:generation,hash,pid,proto,session',
  '1/7':
      'cancel:id;'
      'cancelLocal:id,task;'
      'failed:id,retiring,why;'
      'granted:env,id,slot,waitedMs;'
      'hello:distConfig,generation,pid,proto,purpose,token;'
      'hopeless:etaMs,id,waitedMs;'
      'jobDone:id,seq;'
      'jobEnded:etaMs,id,limitMs,reason,waitedMs,why;'
      'lease:bookMb,capMb,cwd,id,kind,label,light,runKey,via,waitMaxMs,'
      'worktreeExclusive,worktreeRoot;'
      'localDone:exitCode,id,peakMb,ranMs,task;'
      'more:avoid,id,seq,units;'
      'note:id,text;'
      'queued:ahead,etaMs,id,why;'
      'refuse:generation,proto,why;'
      'release:exitCode,id,peakMb,ranMs;'
      'remoteDone:exitCode,id,node,ranMs,task;'
      'remoteLine:id,line,task;'
      'remoteStarted:id,node,slot,task,units;'
      'retire:generation;'
      'retiring:pid;'
      'runLocal:env,id,slot,task,units;'
      'status:id;'
      'statusReply:id,lines;'
      'submit:cwd,flutterVersion,id,kind,label,light,localAllowed,'
      'localBookMb,localCapMb,maxRunMs,nodes,prepareKey,runKey,snapshot,'
      'units,waitMaxMs,work,worktreeExclusive,worktreeRoot;'
      'superseded:id;'
      'unplaceable:id,noNode,units,why;'
      'welcome:generation,hash,pid,proto,session',
  '1/8':
      'cancel:id;'
      'cancelLocal:id,task;'
      'failed:id,retiring,why;'
      'granted:env,hold,id,slot,waitedMs;'
      'hello:distConfig,generation,pid,proto,purpose,token;'
      'hopeless:etaMs,id,waitedMs;'
      'jobDone:id,seq;'
      'jobEnded:etaMs,id,limitMs,reason,waitedMs,why;'
      'lease:bookMb,capMb,cwd,id,kind,label,light,runKey,via,waitMaxMs,'
      'worktreeExclusive,worktreeRoot;'
      'localDone:exitCode,id,peakMb,ranMs,task;'
      'more:avoid,id,seq,units;'
      'note:id,text;'
      'queued:ahead,etaMs,id,why;'
      'refuse:generation,proto,why;'
      'release:exitCode,id,peakMb,ranMs;'
      'remoteDone:exitCode,id,node,ranMs,task;'
      'remoteLine:id,line,task;'
      'remoteStarted:id,node,slot,task,units;'
      'retire:generation;'
      'retiring:pid;'
      'runLocal:env,hold,id,slot,task,units;'
      'status:id;'
      'statusReply:id,lines;'
      'submit:cwd,flutterVersion,id,kind,label,light,localAllowed,'
      'localBookMb,localCapMb,maxRunMs,nodes,prepareKey,runKey,snapshot,'
      'units,waitMaxMs,work,worktreeExclusive,worktreeRoot;'
      'superseded:id;'
      'unplaceable:id,noNode,units,why;'
      'welcome:generation,hash,pid,proto,session',
  '1/9':
      'cancel:id;'
      'cancelLocal:id,task;'
      'failed:id,retiring,why;'
      'granted:env,hold,id,slot,waitedMs;'
      'hello:distConfig,generation,pid,proto,purpose,token;'
      'hopeless:etaMs,id,waitedMs;'
      'jobDone:id,seq;'
      'jobEnded:etaMs,id,limitMs,reason,waitedMs,why;'
      'lease:bookMb,capMb,cwd,id,kind,label,light,runKey,via,waitMaxMs,'
      'worktreeExclusive,worktreeRoot;'
      'localDone:exitCode,id,peakMb,ranMs,task;'
      'more:avoid,id,seq,units;'
      'note:id,text;'
      'queued:ahead,etaMs,id,why;'
      'refuse:generation,proto,why;'
      'release:exitCode,id,peakMb,ranMs;'
      'remoteDone:exitCode,id,node,ranMs,task;'
      'remoteLine:id,line,task;'
      'remoteStarted:id,node,slot,task,units;'
      'retire:generation;'
      'retiring:pid;'
      'runLocal:env,hold,id,slot,task,units;'
      'status:id;'
      'statusReply:id,lines;'
      'submit:cwd,flutterVersion,id,kind,label,light,localAllowed,'
      'localBookMb,localCapMb,maxRunMs,nodes,prepareKey,runKey,snapshot,'
      'units,waitMaxMs,work,worktreeExclusive,worktreeRoot;'
      'superseded:id;'
      'unplaceable:id,noNode,units,why;'
      'welcome:generation,hash,pid,proto,session',
  '1/10':
      'cancel:id;'
      'cancelLocal:id,task;'
      'failed:id,retiring,why;'
      'granted:env,hold,id,slot,waitedMs;'
      'hello:distConfig,generation,pid,proto,purpose,token;'
      'hopeless:etaMs,id,waitedMs;'
      'jobDone:id,seq;'
      'jobEnded:etaMs,id,limitMs,reason,waitedMs,why;'
      'lease:bookMb,capMb,cwd,id,kind,label,light,runKey,via,waitMaxMs,'
      'worktreeExclusive,worktreeRoot;'
      'localDone:exitCode,id,infra,peakMb,ranMs,task;'
      'more:avoid,id,seq,units;'
      'note:id,text;'
      'queued:ahead,etaMs,id,why;'
      'refuse:generation,proto,why;'
      'release:exitCode,id,peakMb,ranMs;'
      'remoteDone:exitCode,id,node,ranMs,task;'
      'remoteLine:id,line,task;'
      'remoteStarted:id,node,slot,task,units;'
      'retire:generation;'
      'retiring:pid;'
      'runLocal:env,hold,id,slot,task,units;'
      'status:id;'
      'statusReply:id,lines;'
      'submit:cwd,flutterVersion,id,kind,label,light,localAllowed,'
      'localBookMb,localCapMb,maxRunMs,nodes,prepareKey,runKey,snapshot,'
      'units,waitMaxMs,work,worktreeExclusive,worktreeRoot;'
      'superseded:id;'
      'unplaceable:id,noNode,units,why;'
      'welcome:generation,hash,pid,proto,session',
  '1/11':
      'cancel:id;'
      'cancelLocal:id,task;'
      'failed:id,retiring,why;'
      'granted:env,hold,id,slot,waitedMs;'
      'hello:distConfig,generation,pid,proto,purpose,token;'
      'hopeless:etaMs,id,waitedMs;'
      'jobDone:id,seq;'
      'jobEnded:etaMs,id,limitMs,reason,waitedMs,why;'
      'lease:bookMb,capMb,cwd,id,kind,label,light,runKey,via,waitMaxMs,'
      'worktreeExclusive,worktreeRoot;'
      'localDone:exitCode,id,infra,peakMb,ranMs,task;'
      'more:avoid,id,seq,units;'
      'note:id,text;'
      'queued:ahead,etaMs,id,why;'
      'refuse:generation,proto,why;'
      'release:exitCode,id,peakMb,ranMs;'
      'remoteDone:exitCode,id,node,ranMs,task;'
      'remoteLine:id,line,task;'
      'remoteLost:id,node,task,why;'
      'remoteStarted:id,node,slot,task,units;'
      'retire:generation;'
      'retiring:pid;'
      'runLocal:env,hold,id,slot,task,units;'
      'status:id;'
      'statusReply:id,lines;'
      'submit:cwd,flutterVersion,id,kind,label,light,localAllowed,'
      'localBookMb,localCapMb,maxRunMs,nodes,prepareKey,runKey,snapshot,'
      'units,waitMaxMs,work,worktreeExclusive,worktreeRoot;'
      'superseded:id;'
      'unplaceable:id,noNode,units,why;'
      'welcome:generation,hash,pid,proto,session',
  '1/12':
      'cancel:id;'
      'cancelLocal:id,task;'
      'failed:id,retiring,why;'
      'granted:env,hold,id,slot,waitedMs;'
      'hello:distConfig,generation,pid,proto,purpose,token;'
      'hopeless:etaMs,id,waitedMs;'
      'jobDone:id,seq;'
      'jobEnded:etaMs,id,limitMs,reason,waitedMs,why;'
      'lease:bookMb,capMb,cwd,id,kind,label,light,runKey,via,waitMaxMs,'
      'worktreeExclusive,worktreeRoot;'
      'localDone:exitCode,id,infra,peakMb,ranMs,task;'
      'more:avoid,id,seq,units;'
      'note:id,text;'
      'queued:ahead,etaMs,id,why;'
      'refuse:generation,proto,why;'
      'release:exitCode,id,peakMb,ranMs;'
      'remoteDone:exitCode,id,node,ranMs,task;'
      'remoteLine:id,line,task;'
      'remoteLost:id,node,task,why;'
      'remoteStarted:id,node,slot,task,units;'
      'retire:generation;'
      'retiring:pid;'
      'runLocal:env,hold,id,slot,task,units;'
      'status:id;'
      'statusReply:id,lines;'
      'submit:cwd,flutterVersion,id,kind,label,light,localAllowed,'
      'localBookMb,localCapMb,maxRunMs,nodes,prepareKey,runKey,snapshot,'
      'units,waitMaxMs,work,worktreeExclusive,worktreeRoot;'
      'superseded:id;'
      'unplaceable:id,noNode,units,why;'
      'welcome:generation,hash,pid,proto,session',
  '1/13':
      'cancel:id;'
      'cancelLocal:id,task;'
      'failed:id,retiring,why;'
      'granted:env,hold,id,slot,waitedMs;'
      'hello:distConfig,generation,pid,proto,purpose,token;'
      'hopeless:etaMs,id,waitedMs;'
      'jobDone:id,seq;'
      'jobEnded:etaMs,id,limitMs,reason,waitedMs,why;'
      'lease:bookMb,capMb,cwd,id,kind,label,light,runKey,via,waitMaxMs,'
      'worktreeExclusive,worktreeRoot;'
      'localDone:exitCode,id,infra,peakMb,ranMs,task;'
      'more:avoid,id,seq,units;'
      'note:id,text;'
      'queued:ahead,etaMs,id,why;'
      'refuse:generation,proto,why;'
      'release:exitCode,id,peakMb,ranMs;'
      'remoteDone:exitCode,id,node,ranMs,task;'
      'remoteLine:id,line,task;'
      'remoteLost:id,node,task,why;'
      'remoteStarted:id,node,slot,task,units;'
      'retire:generation;'
      'retiring:pid;'
      'runLocal:env,hold,id,slot,task,units;'
      'status:id;'
      'statusReply:id,lines;'
      'submit:cwd,flutterVersion,id,kind,label,light,localAllowed,'
      'localBookMb,localCapMb,maxRunMs,nodes,prepareKey,runKey,snapshot,'
      'units,waitMaxMs,work,worktreeExclusive,worktreeRoot;'
      'superseded:id;'
      'unplaceable:id,noNode,units,why;'
      'welcome:generation,hash,pid,proto,session',
  '1/14':
      'cancel:id;'
      'cancelLocal:id,task;'
      'failed:id,retiring,why;'
      'granted:env,hold,id,slot,waitedMs;'
      'hello:distConfig,generation,pid,proto,purpose,token;'
      'hopeless:etaMs,id,waitedMs;'
      'jobDone:id,seq;'
      'jobEnded:etaMs,id,limitMs,reason,waitedMs,why;'
      'lease:bookMb,capMb,cwd,id,kind,label,light,runKey,via,waitMaxMs,'
      'worktreeExclusive,worktreeRoot;'
      'localDone:exitCode,id,infra,peakMb,ranMs,task;'
      'more:avoid,id,seq,units;'
      'note:id,text;'
      'queued:ahead,etaMs,id,why;'
      'refuse:generation,proto,why;'
      'release:exitCode,id,peakMb,ranMs;'
      'remoteDone:exitCode,id,node,ranMs,task;'
      'remoteLine:id,line,task;'
      'remoteLost:id,node,task,why;'
      'remoteStarted:id,node,slot,task,units;'
      'retire:generation;'
      'retiring:pid;'
      'runLocal:env,hold,id,slot,task,units;'
      'status:id;'
      'statusReply:id,lines;'
      'submit:cwd,flutterVersion,id,kind,label,light,localAllowed,'
      'localBookMb,localCapMb,maxRunMs,nodes,prepareKey,runKey,snapshot,'
      'units,waitMaxMs,work,worktreeExclusive,worktreeRoot;'
      'superseded:id;'
      'unplaceable:id,noNode,units,why;'
      'welcome:generation,hash,pid,proto,session',
  '1/15':
      'cancel:id;'
      'cancelLocal:id,task;'
      'failed:id,retiring,why;'
      'granted:env,hold,id,slot,waitedMs;'
      'hello:distConfig,generation,pid,proto,purpose,token;'
      'hopeless:etaMs,id,waitedMs;'
      'jobDone:id,seq;'
      'jobEnded:etaMs,id,limitMs,reason,waitedMs,why;'
      'lease:bookMb,capMb,cwd,id,kind,label,light,runKey,via,waitMaxMs,'
      'worktreeExclusive,worktreeRoot;'
      'localDone:exitCode,id,infra,peakMb,ranMs,task;'
      'more:avoid,id,seq,units;'
      'note:id,text;'
      'queued:ahead,etaMs,id,why;'
      'refuse:generation,proto,why;'
      'release:exitCode,id,peakMb,ranMs;'
      'remoteDone:exitCode,id,node,ranMs,task;'
      'remoteLine:id,line,task;'
      'remoteLost:id,node,task,why;'
      'remoteStarted:id,node,slot,task,units;'
      'retire:generation;'
      'retiring:pid;'
      'runLocal:env,hold,id,slot,task,units;'
      'status:id;'
      'statusReply:id,lines;'
      'submit:cwd,flutterVersion,id,kind,label,light,localAllowed,'
      'localBookMb,localCapMb,maxRunMs,nodes,prepareKey,runKey,snapshot,'
      'units,waitMaxMs,work,worktreeExclusive,worktreeRoot;'
      'superseded:id;'
      'unplaceable:id,noNode,units,why;'
      'welcome:generation,hash,pid,proto,session',
  '1/16':
      'cancel:id;'
      'cancelLocal:id,task;'
      'failed:id,retiring,why;'
      'granted:env,hold,id,slot,waitedMs;'
      'hello:distConfig,generation,pid,proto,purpose,token;'
      'hopeless:etaMs,id,waitedMs;'
      'jobDone:id,seq;'
      'jobEnded:etaMs,id,limitMs,reason,waitedMs,why;'
      'lease:bookMb,capMb,cwd,id,kind,label,light,runKey,via,waitMaxMs,'
      'worktreeExclusive,worktreeRoot;'
      'localDone:exitCode,id,infra,peakMb,ranMs,task;'
      'more:avoid,id,seq,units;'
      'note:id,text;'
      'queued:ahead,etaMs,id,why;'
      'refuse:generation,proto,why;'
      'release:exitCode,id,peakMb,ranMs;'
      'remoteDone:exitCode,id,node,ranMs,task;'
      'remoteLine:id,line,task;'
      'remoteLost:id,node,task,why;'
      'remoteStarted:id,node,slot,task,units;'
      'retire:generation;'
      'retiring:pid;'
      'runLocal:env,hold,id,slot,task,units;'
      'status:id;'
      'statusReply:id,lines;'
      'submit:cwd,flutterVersion,id,kind,label,light,localAllowed,'
      'localBookMb,localCapMb,maxRunMs,nodes,prepareKey,runKey,snapshot,'
      'units,waitMaxMs,work,worktreeExclusive,worktreeRoot;'
      'superseded:id;'
      'unplaceable:id,noNode,units,why;'
      'welcome:generation,hash,pid,proto,session',
  '1/17':
      'cancel:id;'
      'cancelLocal:id,task;'
      'failed:id,retiring,why;'
      'granted:env,hold,id,slot,waitedMs;'
      'hello:distConfig,generation,pid,proto,purpose,token;'
      'hopeless:etaMs,id,waitedMs;'
      'jobDone:id,seq;'
      'jobEnded:etaMs,id,limitMs,reason,waitedMs,why;'
      'lease:bookMb,capMb,cwd,id,kind,label,light,runKey,via,waitMaxMs,'
      'worktreeExclusive,worktreeRoot;'
      'localDone:exitCode,id,infra,peakMb,ranMs,task;'
      'more:avoid,id,seq,units;'
      'note:id,text;'
      'queued:ahead,etaMs,id,why;'
      'refuse:generation,proto,why;'
      'release:exitCode,id,peakMb,ranMs;'
      'remoteDone:exitCode,id,node,ranMs,task;'
      'remoteLine:id,line,task;'
      'remoteLost:id,node,task,why;'
      'remoteStarted:id,node,slot,task,units;'
      'retire:generation;'
      'retiring:pid;'
      'runLocal:env,hold,id,slot,task,units;'
      'status:id;'
      'statusReply:id,lines;'
      'submit:cwd,flutterVersion,id,kind,label,light,localAllowed,'
      'localBookMb,localCapMb,maxRunMs,nodes,prepareKey,runKey,snapshot,'
      'units,waitMaxMs,work,worktreeExclusive,worktreeRoot;'
      'superseded:id;'
      'unplaceable:id,noNode,units,why;'
      'welcome:generation,hash,pid,proto,session',
  '1/18':
      'cancel:id;'
      'cancelLocal:id,task;'
      'failed:id,retiring,why;'
      'granted:env,hold,id,slot,waitedMs;'
      'hello:distConfig,generation,pid,proto,purpose,token;'
      'hopeless:etaMs,id,waitedMs;'
      'jobDone:id,seq;'
      'jobEnded:etaMs,id,limitMs,reason,waitedMs,why;'
      'lease:bookMb,capMb,cwd,id,kind,label,light,runKey,via,waitMaxMs,'
      'worktreeExclusive,worktreeRoot;'
      'localDone:exitCode,id,infra,peakMb,ranMs,task;'
      'more:avoid,id,seq,units;'
      'note:id,text;'
      'queued:ahead,etaMs,id,why;'
      'refuse:generation,proto,why;'
      'release:exitCode,id,peakMb,ranMs;'
      'remoteDone:exitCode,id,node,ranMs,task;'
      'remoteLine:id,line,task;'
      'remoteLost:id,node,task,why;'
      'remoteStarted:id,node,slot,task,units;'
      'retire:generation;'
      'retiring:pid;'
      'runLocal:env,hold,id,slot,task,units;'
      'status:id;'
      'statusReply:id,lines;'
      'submit:cwd,flutterVersion,id,kind,label,light,localAllowed,'
      'localBookMb,localCapMb,maxRunMs,nodes,prepareKey,runKey,snapshot,'
      'units,waitMaxMs,work,worktreeExclusive,worktreeRoot;'
      'superseded:id;'
      'unplaceable:id,noNode,units,why;'
      'welcome:generation,hash,pid,proto,session',
  '1/19':
      'cancel:id;'
      'cancelLocal:id,task;'
      'failed:id,retiring,why;'
      'granted:env,hold,id,slot,waitedMs;'
      'hello:distConfig,generation,pid,proto,purpose,token;'
      'hopeless:etaMs,id,waitedMs;'
      'jobDone:id,seq;'
      'jobEnded:etaMs,id,limitMs,reason,waitedMs,why;'
      'lease:bookMb,capMb,cwd,id,kind,label,light,runKey,via,waitMaxMs,'
      'worktreeExclusive,worktreeRoot;'
      'localDone:exitCode,id,infra,peakMb,ranMs,task;'
      'more:avoid,id,seq,units;'
      'note:id,text;'
      'queued:ahead,etaMs,id,why;'
      'refuse:generation,proto,why;'
      'release:exitCode,id,peakMb,ranMs;'
      'remoteDone:exitCode,id,node,ranMs,task;'
      'remoteLine:id,line,task;'
      'remoteLost:id,node,task,why;'
      'remoteStarted:id,node,slot,task,units;'
      'retire:generation;'
      'retiring:pid;'
      'runLocal:env,hold,id,slot,task,units;'
      'status:id;'
      'statusReply:id,lines;'
      'submit:cwd,flutterVersion,id,kind,label,light,localAllowed,'
      'localBookMb,localCapMb,maxRunMs,nodes,prepareKey,runKey,snapshot,'
      'units,waitMaxMs,work,worktreeExclusive,worktreeRoot;'
      'superseded:id;'
      'unplaceable:id,noNode,units,why;'
      'welcome:generation,hash,pid,proto,session',
  '1/20':
      'cancel:id;'
      'cancelLocal:id,task;'
      'failed:id,retiring,why;'
      'granted:env,hold,id,slot,waitedMs;'
      'hello:distConfig,generation,pid,proto,purpose,token;'
      'hopeless:etaMs,id,waitedMs;'
      'jobDone:id,seq;'
      'jobEnded:etaMs,id,limitMs,reason,waitedMs,why;'
      'lease:bookMb,capMb,cwd,id,kind,label,light,runKey,via,waitMaxMs,'
      'worktreeExclusive,worktreeRoot;'
      'localDone:exitCode,id,infra,peakMb,ranMs,task;'
      'more:avoid,id,seq,units;'
      'note:id,text;'
      'queued:ahead,etaMs,id,why;'
      'refuse:generation,proto,why;'
      'release:exitCode,id,peakMb,ranMs;'
      'remoteDone:exitCode,id,node,ranMs,task;'
      'remoteLine:id,line,task;'
      'remoteLost:id,node,task,why;'
      'remoteStarted:id,node,slot,task,units;'
      'retire:generation;'
      'retiring:pid;'
      'runLocal:env,hold,id,slot,task,units;'
      'status:id;'
      'statusReply:id,lines;'
      'submit:cwd,flutterVersion,id,kind,label,light,localAllowed,'
      'localBookMb,localCapMb,maxRunMs,nodes,prepareKey,runKey,snapshot,'
      'units,waitMaxMs,work,worktreeExclusive,worktreeRoot;'
      'superseded:id;'
      'unplaceable:id,noNode,units,why;'
      'welcome:generation,hash,pid,proto,session',
  '1/23':
      'cancel:id;'
      'cancelLocal:id,task;'
      'failed:id,retiring,why;'
      'granted:env,hold,id,slot,waitedMs;'
      'hello:distConfig,generation,pid,proto,purpose,token;'
      'hopeless:etaMs,id,waitedMs;'
      'jobDone:id,seq;'
      'jobEnded:etaMs,id,limitMs,reason,waitedMs,why;'
      'lease:bookMb,bookMeasured,capMb,cwd,id,kind,label,light,runKey,via,'
      'waitMaxMs,worktreeExclusive,worktreeRoot;'
      'localDone:exitCode,id,infra,peakMb,ranMs,task;'
      'more:avoid,id,seq,units;'
      'note:id,text;'
      'placeable:capMb,flutterVersion,id,kind,nodes,works;'
      'placeableReply:id,nodes;'
      'queued:ahead,etaMs,id,why;'
      'refuse:generation,proto,why;'
      'release:exitCode,id,peakMb,ranMs;'
      'remoteDone:exitCode,id,node,ranMs,task;'
      'remoteLine:id,line,task;'
      'remoteLost:id,node,task,why;'
      'remoteStarted:id,node,slot,task,units;'
      'retire:generation;'
      'retiring:pid;'
      'runLocal:env,hold,id,slot,task,units;'
      'status:id;'
      'statusReply:id,lines;'
      'submit:cwd,flutterVersion,id,kind,label,light,localAllowed,'
      'localBookMb,localBookMeasured,localCapMb,maxRunMs,nodes,prepareKey,'
      'runKey,snapshot,'
      'units,waitMaxMs,work,worktreeExclusive,worktreeRoot;'
      'superseded:id;'
      'unplaceable:id,noNode,units,why;'
      'welcome:generation,hash,pid,proto,session',
  '1/24':
      'cancel:id;'
      'cancelLocal:id,task;'
      'failed:id,retiring,why;'
      'granted:env,hold,id,slot,waitedMs;'
      'hello:distConfig,generation,pid,proto,purpose,token;'
      'hopeless:etaMs,id,waitedMs;'
      'jobDone:id,seq;'
      'jobEnded:etaMs,id,limitMs,reason,waitedMs,why;'
      'lease:bookMb,bookMeasured,capMb,cwd,id,kind,label,light,runKey,via,'
      'waitMaxMs,worktreeExclusive,worktreeRoot;'
      'localDone:exitCode,id,infra,peakMb,ranMs,task;'
      'more:avoid,id,seq,units;'
      'note:id,text;'
      'placeable:capMb,flutterVersion,id,kind,nodes,works;'
      'placeableReply:id,nodes;'
      'queued:ahead,etaMs,id,why;'
      'refuse:generation,proto,why;'
      'release:exitCode,id,peakMb,ranMs;'
      'remoteDone:exitCode,id,node,ranMs,task;'
      'remoteLine:id,line,task;'
      'remoteLost:id,node,task,why;'
      'remoteStarted:id,node,slot,task,units;'
      'retire:generation;'
      'retiring:pid;'
      'runLocal:env,hold,id,slot,task,units;'
      'status:id;'
      'statusReply:id,lines;'
      'submit:cwd,flutterVersion,id,kind,label,light,localAllowed,'
      'localBookMb,localBookMeasured,localCapMb,maxRunMs,nodes,prepareKey,'
      'runKey,snapshot,'
      'units,waitMaxMs,work,worktreeExclusive,worktreeRoot;'
      'superseded:id;'
      'unplaceable:id,noNode,units,why;'
      'welcome:generation,hash,pid,proto,session',
  '1/25':
      'cancel:id;'
      'cancelLocal:id,task;'
      'failed:id,retiring,why;'
      'granted:env,hold,id,slot,waitedMs;'
      'hello:distConfig,generation,pid,proto,purpose,token;'
      'hopeless:etaMs,id,waitedMs;'
      'jobDone:id,seq;'
      'jobEnded:etaMs,id,limitMs,reason,waitedMs,why;'
      'lease:bookMb,bookMeasured,capMb,cwd,id,kind,label,light,runKey,via,'
      'waitMaxMs,worktreeExclusive,worktreeRoot;'
      'localDone:exitCode,id,infra,peakMb,ranMs,task;'
      'more:avoid,id,seq,units;'
      'note:id,text;'
      'placeable:capMb,flutterVersion,id,kind,nodes,works;'
      'placeableReply:id,nodes;'
      'queued:ahead,etaMs,id,why;'
      'refuse:generation,proto,why;'
      'release:exitCode,id,peakMb,ranMs;'
      'remoteDone:exitCode,id,node,ranMs,task;'
      'remoteLine:id,line,task;'
      'remoteLost:id,node,task,why;'
      'remoteStarted:id,node,slot,task,units;'
      'retire:generation;'
      'retiring:pid;'
      'runLocal:env,hold,id,slot,task,units;'
      'status:id;'
      'statusReply:id,lines;'
      'submit:cwd,flutterVersion,id,kind,label,light,localAllowed,'
      'localBookMb,localBookMeasured,localCapMb,maxRunMs,nodes,prepareKey,'
      'runKey,snapshot,'
      'units,waitMaxMs,work,worktreeExclusive,worktreeRoot;'
      'superseded:id;'
      'unplaceable:id,noNode,units,why;'
      'welcome:generation,hash,pid,proto,session',
  '1/26':
      'cancel:id;'
      'cancelLocal:id,task;'
      'failed:id,retiring,why;'
      'granted:env,hold,id,slot,waitedMs;'
      'hello:distConfig,generation,pid,proto,purpose,token;'
      'hopeless:etaMs,id,waitedMs;'
      'jobDone:id,seq;'
      'jobEnded:etaMs,id,limitMs,reason,waitedMs,why;'
      'lease:bookMb,bookMeasured,capMb,cwd,id,kind,label,light,runKey,via,'
      'waitMaxMs,worktreeExclusive,worktreeRoot;'
      'localDone:exitCode,id,infra,peakMb,ranMs,task;'
      'more:avoid,id,seq,units;'
      'note:id,text;'
      'placeable:capMb,flutterVersion,id,kind,nodes,works;'
      'placeableReply:id,nodes;'
      'queued:ahead,etaMs,id,why;'
      'refuse:generation,proto,why;'
      'release:exitCode,id,peakMb,ranMs;'
      'remoteDone:exitCode,id,node,ranMs,task;'
      'remoteLine:id,line,task;'
      'remoteLost:id,node,task,why;'
      'remoteStarted:id,node,slot,task,units;'
      'retire:generation;'
      'retiring:pid;'
      'runLocal:env,hold,id,slot,task,units;'
      'status:id;'
      'statusReply:id,lines;'
      'submit:cwd,flutterVersion,id,kind,label,light,localAllowed,'
      'localBookMb,localBookMeasured,localCapMb,maxRunMs,nodes,prepareKey,'
      'runKey,snapshot,'
      'units,waitMaxMs,work,worktreeExclusive,worktreeRoot;'
      'superseded:id;'
      'unplaceable:id,noNode,stalled,units,why;'
      'welcome:generation,hash,pid,proto,session',
  '1/27':
      'cancel:id;'
      'cancelLocal:id,task;'
      'failed:id,retiring,why;'
      'granted:env,hold,id,slot,waitedMs;'
      'hello:distConfig,generation,pid,proto,purpose,token;'
      'hopeless:etaMs,id,waitedMs;'
      'jobDone:id,seq;'
      'jobEnded:etaMs,id,limitMs,reason,waitedMs,why;'
      'lease:bookMb,bookMeasured,capMb,cwd,id,kind,label,light,runKey,via,'
      'waitMaxMs,worktreeExclusive,worktreeRoot;'
      'localDone:exitCode,id,infra,peakMb,ranMs,task;'
      'more:avoid,id,seq,units;'
      'note:id,text;'
      'placeable:capMb,flutterVersion,id,kind,nodes,works;'
      'placeableReply:id,nodes;'
      'queued:ahead,etaMs,id,why;'
      'refuse:generation,proto,why;'
      'release:exitCode,id,peakMb,ranMs;'
      'remoteDone:exitCode,id,node,ranMs,task;'
      'remoteLine:id,line,task;'
      'remoteLost:id,node,task,why;'
      'remoteStarted:id,node,slot,task,units;'
      'retire:generation;'
      'retiring:pid;'
      'runLocal:env,hold,id,slot,task,units;'
      'status:id;'
      'statusReply:id,lines;'
      'submit:cwd,flutterVersion,id,kind,label,light,localAllowed,'
      'localBookMb,localBookMeasured,localCapMb,maxRunMs,nodes,prepareKey,'
      'runKey,snapshot,'
      'units,waitMaxMs,work,worktreeExclusive,worktreeRoot;'
      'superseded:id;'
      'unplaceable:id,noNode,stalled,units,why;'
      'welcome:generation,hash,pid,proto,session',
  '1/28':
      'cancel:id;'
      'cancelLocal:id,task;'
      'failed:id,retiring,why;'
      'granted:env,hold,id,slot,waitedMs;'
      'hello:distConfig,generation,pid,proto,purpose,token;'
      'hopeless:etaMs,id,waitedMs;'
      'jobDone:id,seq;'
      'jobEnded:etaMs,id,limitMs,reason,waitedMs,why;'
      'lease:bookMb,bookMeasured,capMb,cwd,id,kind,label,light,runKey,via,'
      'waitMaxMs,worktreeExclusive,worktreeRoot;'
      'localDone:exitCode,id,infra,peakMb,ranMs,task;'
      'more:avoid,id,seq,units;'
      'note:id,text;'
      'placeable:capMb,flutterVersion,id,kind,nodes,works;'
      'placeableReply:id,nodes;'
      'queued:ahead,etaMs,id,why;'
      'refuse:generation,proto,why;'
      'release:exitCode,id,peakMb,ranMs;'
      'remoteDone:exitCode,id,node,ranMs,task;'
      'remoteLine:id,line,task;'
      'remoteLost:id,node,task,why;'
      'remoteStarted:id,node,slot,task,units;'
      'retire:generation;'
      'retiring:pid;'
      'runLocal:env,hold,id,slot,task,units;'
      'status:id;'
      'statusReply:id,lines;'
      'submit:cwd,flutterVersion,id,kind,label,light,localAllowed,'
      'localBookMb,localBookMeasured,localCapMb,maxRunMs,nodes,prepareKey,'
      'runKey,snapshot,'
      'units,waitMaxMs,work,worktreeExclusive,worktreeRoot;'
      'superseded:id;'
      'unplaceable:id,noNode,stalled,units,why;'
      'welcome:generation,hash,pid,proto,session',
  '1/29':
      'cancel:id;'
      'cancelLocal:id,task;'
      'failed:id,retiring,why;'
      'granted:env,hold,id,slot,waitedMs;'
      'hello:distConfig,generation,pid,proto,purpose,token;'
      'hopeless:etaMs,id,waitedMs;'
      'jobDone:id,seq;'
      'jobEnded:etaMs,id,limitMs,reason,waitedMs,why;'
      'lease:bookMb,bookMeasured,capMb,cwd,id,kind,label,light,runKey,via,'
      'waitMaxMs,worktreeExclusive,worktreeRoot;'
      'localDone:exitCode,id,infra,peakMb,ranMs,task;'
      'more:avoid,id,seq,units;'
      'note:id,text;'
      'placeable:capMb,flutterVersion,id,kind,nodes,works;'
      'placeableReply:id,nodes;'
      'queued:ahead,etaMs,id,why;'
      'refuse:generation,proto,why;'
      'release:exitCode,id,peakMb,ranMs;'
      'remoteDone:exitCode,id,node,ranMs,task;'
      'remoteLine:id,line,task;'
      'remoteLost:id,node,task,why;'
      'remoteStarted:id,node,slot,task,units;'
      'retire:generation;'
      'retiring:pid;'
      'runLocal:env,hold,id,slot,task,units;'
      'status:id;'
      'statusReply:id,lines;'
      'submit:cwd,flutterVersion,id,kind,label,light,localAllowed,'
      'localBookMb,localBookMeasured,localCapMb,maxRunMs,nodes,prepareKey,'
      'runKey,snapshot,'
      'units,waitMaxMs,work,worktreeExclusive,worktreeRoot;'
      'superseded:id;'
      'unplaceable:id,noNode,stalled,units,why;'
      'welcome:generation,hash,pid,proto,session',
  '1/30':
      'cancel:id;'
      'cancelLocal:id,task;'
      'failed:id,retiring,why;'
      'granted:env,hold,id,slot,waitedMs;'
      'hello:distConfig,generation,pid,proto,purpose,token;'
      'hopeless:etaMs,id,waitedMs;'
      'jobDone:id,seq;'
      'jobEnded:etaMs,id,limitMs,reason,waitedMs,why;'
      'lease:bookMb,bookMeasured,capMb,cwd,id,kind,label,light,runKey,via,'
      'waitMaxMs,worktreeExclusive,worktreeRoot;'
      'localDone:exitCode,id,infra,peakMb,ranMs,task;'
      'more:avoid,id,seq,units;'
      'note:id,text;'
      'placeable:capMb,flutterVersion,id,kind,nodes,works;'
      'placeableReply:id,nodes;'
      'queued:ahead,etaMs,id,why;'
      'refuse:generation,proto,why;'
      'release:exitCode,id,peakMb,ranMs;'
      'remoteDone:exitCode,id,node,ranMs,task;'
      'remoteLine:id,line,task;'
      'remoteLost:id,node,task,why;'
      'remoteStarted:id,node,slot,task,units;'
      'retire:generation;'
      'retiring:pid;'
      'runLocal:env,hold,id,slot,task,units;'
      'status:id;'
      'statusReply:id,lines;'
      'submit:cwd,flutterVersion,id,kind,label,light,localAllowed,'
      'localBookMb,localBookMeasured,localCapMb,maxRunMs,nodes,prepareKey,'
      'runKey,snapshot,'
      'units,waitMaxMs,work,worktreeExclusive,worktreeRoot;'
      'superseded:id;'
      'unplaceable:id,noNode,stalled,units,why;'
      'welcome:generation,hash,pid,proto,session',
  '1/31':
      'cancel:id;'
      'cancelLocal:id,task;'
      'failed:id,retiring,why;'
      'granted:env,hold,id,slot,waitedMs;'
      'hello:distConfig,generation,pid,proto,purpose,token;'
      'hopeless:etaMs,id,waitedMs;'
      'jobDone:id,seq;'
      'jobEnded:etaMs,id,limitMs,reason,waitedMs,why;'
      'lease:bookMb,bookMeasured,capMb,cwd,id,kind,label,light,runKey,via,'
      'waitMaxMs,worktreeExclusive,worktreeRoot;'
      'localDone:exitCode,id,infra,peakMb,ranMs,task;'
      'more:avoid,id,seq,units;'
      'note:id,text;'
      'placeable:capMb,flutterVersion,id,kind,nodes,works;'
      'placeableReply:id,nodes;'
      'queued:ahead,etaMs,id,why;'
      'refuse:generation,proto,why;'
      'release:exitCode,id,peakMb,ranMs;'
      'remoteDone:exitCode,id,node,ranMs,task;'
      'remoteLine:id,line,task;'
      'remoteLost:id,node,task,why;'
      'remoteStarted:id,node,slot,task,units;'
      'retire:generation;'
      'retiring:pid;'
      'runLocal:env,hold,id,slot,task,units;'
      'status:id;'
      'statusReply:id,lines;'
      'submit:cwd,flutterVersion,id,kind,label,light,localAllowed,'
      'localBookMb,localBookMeasured,localCapMb,maxRunMs,nodes,prepareKey,'
      'runKey,snapshot,'
      'units,waitMaxMs,work,worktreeExclusive,worktreeRoot;'
      'superseded:id;'
      'unplaceable:id,noNode,stalled,units,why;'
      'welcome:generation,hash,pid,proto,session',
  '1/32':
      'cancel:id;'
      'cancelLocal:id,task;'
      'failed:id,retiring,why;'
      'granted:env,hold,id,slot,waitedMs;'
      'hello:distConfig,generation,pid,proto,purpose,token;'
      'hopeless:etaMs,id,waitedMs;'
      'jobDone:id,seq;'
      'jobEnded:etaMs,id,limitMs,reason,waitedMs,why;'
      'lease:bookMb,bookMeasured,capMb,cwd,id,kind,label,light,runKey,via,'
      'waitMaxMs,worktreeExclusive,worktreeRoot;'
      'localDone:exitCode,id,infra,peakMb,ranMs,task;'
      'more:avoid,id,seq,units;'
      'note:id,text;'
      'placeable:capMb,flutterVersion,id,kind,nodes,works;'
      'placeableReply:id,nodes;'
      'queued:ahead,etaMs,id,why;'
      'refuse:generation,proto,why;'
      'release:exitCode,id,peakMb,ranMs;'
      'remoteDone:exitCode,id,node,ranMs,task;'
      'remoteLine:id,line,task;'
      'remoteLost:id,node,task,why;'
      'remoteStarted:id,node,slot,task,units;'
      'retire:generation;'
      'retiring:pid;'
      'runLocal:env,hold,id,slot,task,units;'
      'status:id;'
      'statusReply:id,lines;'
      'submit:cwd,flutterVersion,id,kind,label,light,localAllowed,'
      'localBookMb,localBookMeasured,localCapMb,maxRunMs,nodes,prepareKey,'
      'runKey,snapshot,'
      'units,waitMaxMs,work,worktreeExclusive,worktreeRoot;'
      'superseded:id;'
      'unplaceable:id,noNode,stalled,units,why;'
      'welcome:generation,hash,pid,proto,session',
  '1/33':
      'cancel:id;'
      'cancelLocal:id,task;'
      'failed:id,retiring,why;'
      'granted:env,hold,id,slot,waitedMs;'
      'hello:distConfig,generation,pid,proto,purpose,token;'
      'hopeless:etaMs,id,waitedMs;'
      'jobDone:id,seq;'
      'jobEnded:etaMs,id,limitMs,reason,waitedMs,why;'
      'lease:bookMb,bookMeasured,capMb,cwd,id,kind,label,light,runKey,via,'
      'waitMaxMs,worktreeExclusive,worktreeRoot;'
      'localDone:exitCode,id,infra,peakMb,ranMs,task;'
      'more:avoid,id,seq,units;'
      'note:id,text;'
      'placeable:capMb,flutterVersion,id,kind,nodes,works;'
      'placeableReply:id,nodes;'
      'queued:ahead,etaMs,id,why;'
      'refuse:generation,proto,why;'
      'release:exitCode,id,peakMb,ranMs;'
      'remoteDone:exitCode,id,node,ranMs,task;'
      'remoteLine:id,line,task;'
      'remoteLost:id,node,task,why;'
      'remoteStarted:id,node,slot,task,units;'
      'retire:generation;'
      'retiring:pid;'
      'runLocal:env,hold,id,slot,task,units;'
      'status:id;'
      'statusReply:id,lines;'
      'submit:cwd,flutterVersion,id,kind,label,light,localAllowed,'
      'localBookMb,localBookMeasured,localCapMb,maxRunMs,nodes,prepareKey,'
      'runKey,snapshot,'
      'units,waitMaxMs,work,worktreeExclusive,worktreeRoot;'
      'superseded:id;'
      'unplaceable:id,noNode,stalled,units,why;'
      'welcome:generation,hash,pid,proto,session',
  '1/34':
      'cancel:id;'
      'cancelLocal:id,task;'
      'failed:id,retiring,why;'
      'granted:env,hold,id,slot,waitedMs;'
      'hello:distConfig,generation,pid,proto,purpose,token;'
      'hopeless:etaMs,id,waitedMs;'
      'jobDone:id,seq;'
      'jobEnded:etaMs,id,limitMs,reason,waitedMs,why;'
      'lease:bookMb,bookMeasured,capMb,cwd,id,kind,label,light,runKey,via,'
      'waitMaxMs,worktreeExclusive,worktreeRoot;'
      'localDone:exitCode,id,infra,peakMb,ranMs,task;'
      'more:avoid,id,seq,units;'
      'note:id,text;'
      'placeable:capMb,flutterVersion,id,kind,nodes,works;'
      'placeableReply:id,nodes;'
      'queued:ahead,etaMs,id,why;'
      'refuse:generation,proto,why;'
      'release:exitCode,id,peakMb,ranMs;'
      'remoteDone:exitCode,id,node,ranMs,task;'
      'remoteLine:id,line,task;'
      'remoteLost:id,node,task,why;'
      'remoteStarted:id,node,slot,task,units;'
      'retire:generation;'
      'retiring:pid;'
      'runLocal:env,hold,id,slot,task,units;'
      'status:id;'
      'statusReply:id,lines;'
      'submit:cwd,flutterVersion,id,kind,label,light,localAllowed,'
      'localBookMb,localBookMeasured,localCapMb,maxRunMs,nodes,prepareKey,'
      'runKey,snapshot,'
      'units,waitMaxMs,work,worktreeExclusive,worktreeRoot;'
      'superseded:id;'
      'unplaceable:id,noNode,stalled,units,why;'
      'welcome:generation,hash,pid,proto,session',
  '1/35':
      'cancel:id;'
      'cancelLocal:id,task;'
      'failed:id,retiring,why;'
      'granted:env,hold,id,slot,waitedMs;'
      'hello:distConfig,generation,pid,proto,purpose,token;'
      'hopeless:etaMs,id,waitedMs;'
      'jobDone:id,seq;'
      'jobEnded:etaMs,id,limitMs,reason,waitedMs,why;'
      'lease:bookMb,bookMeasured,capMb,cwd,id,kind,label,light,runKey,via,'
      'waitMaxMs,worktreeExclusive,worktreeRoot;'
      'localDone:exitCode,id,infra,peakMb,ranMs,task;'
      'more:avoid,id,seq,units;'
      'note:id,text;'
      'placeable:capMb,flutterVersion,id,kind,nodes,works;'
      'placeableReply:id,nodes;'
      'queued:ahead,etaMs,id,why;'
      'refuse:generation,proto,why;'
      'release:exitCode,id,peakMb,ranMs;'
      'remoteDone:exitCode,id,node,ranMs,task;'
      'remoteLine:id,line,task;'
      'remoteLost:id,node,task,why;'
      'remoteStarted:id,node,slot,task,units;'
      'retire:generation;'
      'retiring:pid;'
      'runLocal:env,hold,id,slot,task,units;'
      'status:id;'
      'statusReply:id,lines;'
      'submit:cwd,flutterVersion,id,kind,label,light,localAllowed,'
      'localBookMb,localBookMeasured,localCapMb,maxRunMs,nodes,prepareKey,'
      'runKey,snapshot,'
      'units,waitMaxMs,work,worktreeExclusive,worktreeRoot;'
      'superseded:id;'
      'unplaceable:id,noNode,stalled,units,why;'
      'welcome:generation,hash,pid,proto,session',
  '1/36':
      'cancel:id;'
      'cancelLocal:id,task;'
      'failed:id,retiring,why;'
      'granted:env,hold,id,slot,waitedMs;'
      'hello:distConfig,generation,pid,proto,purpose,token;'
      'hopeless:etaMs,id,waitedMs;'
      'jobDone:id,seq;'
      'jobEnded:etaMs,id,limitMs,reason,waitedMs,why;'
      'lease:bookMb,bookMeasured,capMb,cwd,id,kind,label,light,runKey,via,'
      'waitMaxMs,worktreeExclusive,worktreeRoot;'
      'localDone:exitCode,id,infra,peakMb,ranMs,task;'
      'more:avoid,id,seq,units;'
      'note:id,text;'
      'placeable:capMb,flutterVersion,id,kind,nodes,works;'
      'placeableReply:id,nodes;'
      'queued:ahead,etaMs,id,why;'
      'refuse:generation,proto,why;'
      'release:exitCode,id,peakMb,ranMs;'
      'remoteDone:exitCode,id,node,ranMs,task;'
      'remoteLine:id,line,task;'
      'remoteLost:id,node,task,why;'
      'remoteStarted:id,node,slot,task,units;'
      'retire:generation;'
      'retiring:pid;'
      'runLocal:env,hold,id,slot,task,units;'
      'status:id;'
      'statusReply:id,lines;'
      'submit:cwd,flutterVersion,id,kind,label,light,localAllowed,'
      'localBookMb,localBookMeasured,localCapMb,maxRunMs,nodes,prepareKey,'
      'runKey,snapshot,'
      'units,waitMaxMs,work,worktreeExclusive,worktreeRoot;'
      'superseded:id;'
      'unplaceable:id,noNode,stalled,units,why;'
      'welcome:generation,hash,pid,proto,session',
  '1/37':
      'cancel:id;'
      'cancelLocal:id,task;'
      'failed:id,retiring,why;'
      'granted:env,hold,id,slot,waitedMs;'
      'hello:distConfig,generation,pid,proto,purpose,token;'
      'hopeless:etaMs,id,waitedMs;'
      'jobDone:id,seq;'
      'jobEnded:etaMs,id,limitMs,reason,waitedMs,why;'
      'lease:bookMb,bookMeasured,capMb,cwd,id,kind,label,light,runKey,via,'
      'waitMaxMs,worktreeExclusive,worktreeRoot;'
      'localDone:exitCode,id,infra,peakMb,ranMs,task;'
      'more:avoid,id,seq,units;'
      'note:id,text;'
      'placeable:capMb,flutterVersion,id,kind,nodes,works;'
      'placeableReply:id,nodes;'
      'queued:ahead,etaMs,id,why;'
      'refuse:generation,proto,why;'
      'release:exitCode,id,peakMb,ranMs;'
      'remoteDone:exitCode,id,node,ranMs,task;'
      'remoteLine:id,line,task;'
      'remoteLost:id,node,task,why;'
      'remoteStarted:id,node,slot,task,units;'
      'retire:generation;'
      'retiring:pid;'
      'runLocal:env,hold,id,slot,task,units;'
      'status:id;'
      'statusReply:id,lines;'
      'submit:cwd,flutterVersion,id,kind,label,light,localAllowed,'
      'localBookMb,localBookMeasured,localCapMb,maxRunMs,nodes,prepareKey,'
      'runKey,snapshot,'
      'units,waitMaxMs,work,worktreeExclusive,worktreeRoot;'
      'superseded:id;'
      'unplaceable:id,noNode,stalled,units,why;'
      'welcome:generation,hash,pid,proto,session',
  '1/38':
      'cancel:id;'
      'cancelLocal:id,task;'
      'failed:id,retiring,why;'
      'granted:env,hold,id,slot,waitedMs;'
      'hello:distConfig,generation,pid,proto,purpose,token;'
      'hopeless:etaMs,id,waitedMs;'
      'jobDone:id,seq;'
      'jobEnded:etaMs,id,limitMs,reason,waitedMs,why;'
      'lease:bookMb,bookMeasured,capMb,cwd,id,kind,label,light,runKey,via,'
      'waitMaxMs,worktreeExclusive,worktreeRoot;'
      'localDone:exitCode,id,infra,peakMb,ranMs,task;'
      'more:avoid,id,seq,units;'
      'note:id,text;'
      'placeable:capMb,flutterVersion,id,kind,nodes,works;'
      'placeableReply:id,nodes;'
      'queued:ahead,etaMs,id,why;'
      'refuse:generation,proto,why;'
      'release:exitCode,id,peakMb,ranMs;'
      'remoteDone:exitCode,id,node,ranMs,task;'
      'remoteLine:id,line,task;'
      'remoteLost:id,node,task,why;'
      'remoteStarted:id,node,slot,task,units;'
      'retire:generation;'
      'retiring:pid;'
      'runLocal:env,hold,id,slot,task,units;'
      'status:id;'
      'statusReply:id,lines;'
      'submit:cwd,flutterVersion,id,kind,label,light,localAllowed,'
      'localBookMb,localBookMeasured,localCapMb,maxRunMs,nodes,prepareKey,'
      'runKey,snapshot,'
      'units,waitMaxMs,work,worktreeExclusive,worktreeRoot;'
      'superseded:id;'
      'unplaceable:id,noNode,stalled,units,why;'
      'welcome:generation,hash,pid,proto,session',
  '1/40':
      'cancel:id;'
      'cancelLocal:id,task;'
      'failed:id,retiring,why;'
      'granted:env,hold,id,slot,waitedMs;'
      'hello:delegate,distConfig,generation,pid,proto,purpose,token;'
      'hopeless:etaMs,id,waitedMs;'
      'jobDone:id,seq;'
      'jobEnded:etaMs,id,limitMs,reason,waitedMs,why;'
      'lease:bookMb,bookMeasured,capMb,cwd,id,kind,label,light,runKey,via,'
      'waitMaxMs,worktreeExclusive,worktreeRoot;'
      'localDone:exitCode,id,infra,peakMb,ranMs,task;'
      'more:avoid,id,seq,units;'
      'note:id,text;'
      'placeable:capMb,flutterVersion,id,kind,nodes,works;'
      'placeableReply:id,nodes;'
      'queued:ahead,etaMs,id,why;'
      'refuse:delegate,generation,proto,why;'
      'release:exitCode,id,peakMb,ranMs;'
      'remoteDone:exitCode,id,node,ranMs,task;'
      'remoteLine:id,line,task;'
      'remoteLost:id,node,task,why;'
      'remoteStarted:id,node,slot,task,units;'
      'retire:generation;'
      'retiring:pid;'
      'runLocal:env,hold,id,slot,task,units;'
      'status:id;'
      'statusReply:id,lines;'
      'submit:cwd,flutterVersion,id,kind,label,light,localAllowed,'
      'localBookMb,localBookMeasured,localCapMb,maxRunMs,nodes,prepareKey,'
      'runKey,snapshot,'
      'units,waitMaxMs,work,worktreeExclusive,worktreeRoot;'
      'superseded:id;'
      'unplaceable:id,noNode,stalled,units,why;'
      'welcome:delegate,generation,hash,pid,proto,session',
  '1/41':
      'cancel:id;'
      'cancelLocal:id,task;'
      'failed:id,retiring,why;'
      'granted:env,hold,id,slot,waitedMs;'
      'hello:delegate,distConfig,generation,pid,proto,purpose,token;'
      'hopeless:etaMs,id,waitedMs;'
      'jobDone:id,seq;'
      'jobEnded:etaMs,id,limitMs,reason,waitedMs,why;'
      'lease:bookMb,bookMeasured,capMb,cwd,id,kind,label,light,runKey,via,'
      'waitMaxMs,worktreeExclusive,worktreeRoot;'
      'localDone:exitCode,id,infra,peakMb,ranMs,task;'
      'more:avoid,id,seq,units;'
      'note:id,text;'
      'placeable:capMb,flutterVersion,id,kind,nodes,works;'
      'placeableReply:id,nodes;'
      'queued:ahead,etaMs,id,why;'
      'refuse:delegate,generation,proto,why;'
      'release:exitCode,id,peakMb,ranMs;'
      'remoteDone:exitCode,id,node,ranMs,task;'
      'remoteLine:id,line,task;'
      'remoteLost:id,node,task,why;'
      'remoteStarted:id,node,slot,task,units;'
      'retire:generation;'
      'retiring:pid;'
      'runLocal:env,hold,id,slot,task,units;'
      'status:id;'
      'statusReply:id,lines;'
      'submit:cwd,flutterVersion,id,kind,label,light,localAllowed,'
      'localBookMb,localBookMeasured,localCapMb,maxRunMs,nodes,prepareKey,'
      'runKey,snapshot,'
      'units,waitMaxMs,work,worktreeExclusive,worktreeRoot;'
      'superseded:id;'
      'unplaceable:id,noNode,stalled,units,why;'
      'welcome:delegate,generation,hash,pid,proto,session',
  '1/42':
      'cancel:id;'
      'cancelLocal:id,task;'
      'failed:id,retiring,why;'
      'granted:env,hold,id,slot,waitedMs;'
      'hello:delegate,distConfig,generation,pid,proto,purpose,token;'
      'hopeless:etaMs,id,waitedMs;'
      'jobDone:id,seq;'
      'jobEnded:etaMs,id,limitMs,reason,waitedMs,why;'
      'lease:bookMb,bookMeasured,capMb,cwd,id,kind,label,light,runKey,via,'
      'waitMaxMs,worktreeExclusive,worktreeRoot;'
      'localDone:exitCode,id,infra,peakMb,ranMs,task;'
      'more:avoid,id,seq,units;'
      'note:id,text;'
      'placeable:capMb,flutterVersion,id,kind,nodes,works;'
      'placeableReply:id,nodes;'
      'queued:ahead,etaMs,id,why;'
      'refuse:delegate,generation,proto,why;'
      'release:exitCode,id,peakMb,ranMs;'
      'remoteDone:exitCode,id,node,ranMs,task;'
      'remoteLine:id,line,task;'
      'remoteLost:id,node,task,why;'
      'remoteStarted:id,node,slot,task,units;'
      'retire:generation;'
      'retiring:pid;'
      'runLocal:env,hold,id,slot,task,units;'
      'status:id;'
      'statusReply:id,lines;'
      'submit:cwd,flutterVersion,id,kind,label,light,localAllowed,'
      'localBookMb,localBookMeasured,localCapMb,maxRunMs,nodes,prepareKey,'
      'runKey,snapshot,'
      'units,waitMaxMs,work,worktreeExclusive,worktreeRoot;'
      'superseded:id;'
      'unplaceable:id,noNode,stalled,units,why;'
      'welcome:delegate,generation,hash,pid,proto,session',
  '1/43':
      'cancel:id;'
      'cancelLocal:id,task;'
      'failed:id,retiring,why;'
      'granted:env,hold,id,slot,waitedMs;'
      'hello:delegate,distConfig,generation,pid,proto,purpose,token;'
      'hopeless:etaMs,id,waitedMs;'
      'jobDone:id,seq;'
      'jobEnded:etaMs,id,limitMs,reason,waitedMs,why;'
      'lease:bookMb,bookMeasured,capMb,cwd,id,kind,label,light,runKey,via,'
      'waitMaxMs,worktreeExclusive,worktreeRoot;'
      'localDone:exitCode,id,infra,peakMb,ranMs,task;'
      'more:avoid,id,seq,units;'
      'note:id,text;'
      'placeable:capMb,flutterVersion,id,kind,nodes,works;'
      'placeableReply:id,nodes;'
      'queued:ahead,etaMs,id,why;'
      'refuse:delegate,generation,proto,why;'
      'release:exitCode,id,peakMb,ranMs;'
      'remoteDone:exitCode,id,node,ranMs,task;'
      'remoteLine:id,line,task;'
      'remoteLost:id,node,task,why;'
      'remoteStarted:id,node,slot,task,units;'
      'retire:generation;'
      'retiring:pid;'
      'runLocal:env,hold,id,slot,task,units;'
      'status:id;'
      'statusReply:id,lines;'
      'submit:cwd,flutterVersion,id,kind,label,light,localAllowed,'
      'localBookMb,localBookMeasured,localCapMb,maxRunMs,nodes,prepareKey,'
      'runKey,snapshot,'
      'units,waitMaxMs,work,worktreeExclusive,worktreeRoot;'
      'superseded:id;'
      'unplaceable:id,noNode,stalled,units,why;'
      'welcome:delegate,generation,hash,pid,proto,session',
  '1/44': _fields44,
  '1/45': _fields44,
  '1/46': _fields44,
  '1/47': _fields44,
  '1/48': _fields44,
  '1/49': _fields44,
  '1/50': _fields44,
  '1/51': _fields44,
  '1/52': _fields44,
  '1/53': _fields44,
  '1/55': _fields44,
  '1/56': _fields44,
  '1/57': _fields44,
  '1/58': _fields44,
  '1/59': _fields44,
  '1/60': _fields44,
  '1/61': _fields44,
  '1/62': _fields44,
  '1/63': _fields44,
  '1/65': _fields44,
  '1/66': _fields44,
  '1/67': _fields44,
  '1/68': _fields44,
  '1/69': _fields44,
  '1/70': _fields44,
  '1/71': _fields44,
  '1/72': _fields44,
  '1/54': _fields44,
  '1/73': _fields44,
  '1/74': _fields44,
  '1/75': _fields44,
  '1/76': _fields44,
  '1/77': _fields44,
  '1/78': _fields44,
  '1/79': _fields44,
  '1/80': _fields44,
  '1/81': _fields44,
  '1/82': _fields44,
  '1/83': _fields44,
  '1/84': _fields44,
  '1/85': _fields44,
  '1/86': _fields44,
  '1/87': _fields44,
  '1/88': _fields44,
  '1/89': _fields44,
  '1/90': _fields90,
  '1/92': _fields90,
  '1/93': _fields90,
  '1/94': _fields90,
  '1/96': _fields96,
  '1/97': _fields96,
  '1/98': _fields96,
  '1/99': _fields99,
  '1/100': _fields99,
  '1/101': _fields99,
  '1/102': _fields99,
  '1/103': _fields99,
  '1/104': _fields104,
  '1/105': _fields104,
  '1/106': _fields104,
  '1/107': _fields104,
  '1/108': _fields104,
  '1/109': _fields104,
  '1/110': _fields104,
  '1/111': _fields104,
  '1/112': _fields104,
  '1/113': _fields104,
  '1/114': _fields104,
  '1/115': _fields104,
  '1/116': _fields104,
  '1/117': _fields104,
  '1/118': _fields104,
  '1/119': _fields104,
  '1/120': _fields120,
  '1/121': _fields120,
  '1/122': _fields120,
  '1/123': _fields120,
};

/// `remoteDone` may say that the batch was ended at its time limit.
final String _fields120 = _fields104.replaceFirst(
  'remoteDone:exitCode,id,node,',
  'remoteDone:exitCode,id,infra,node,',
);

/// `lease` and `submit` may say since when they are wanted.
final String _fields104 = _fields99
    .replaceFirst('runKey,threads,urgent,', 'runKey,sinceMs,threads,urgent,')
    .replaceFirst('runKey,snapshot,', 'runKey,sinceMs,snapshot,');

/// `cancel` says which local tasks go on.
final String _fields99 = _fields96.replaceFirst(
  'cancel:id;',
  'cancel:begun,id;',
);

/// A `lease` may say how it compiles, with how many threads of its own, and what
/// it is a step of.
final String _fields96 = _fields90
    .replaceFirst('capMb,cwd,id,kind', 'capMb,compile,cwd,id,kind')
    .replaceFirst(
      'light,runKey,urgent,via,',
      'light,parent,runKey,threads,urgent,via,',
    );

/// `lease` and `submit` may say why they are `urgent`.
final String _fields90 = _fields44
    .replaceFirst(',runKey,via,', ',runKey,urgent,via,')
    .replaceFirst('units,waitMaxMs,', 'units,urgent,waitMaxMs,');

const String _fields44 =
    'cancel:id;'
    'cancelLocal:id,task;'
    'failed:id,retiring,why;'
    'granted:env,hold,id,slot,waitedMs;'
    'hello:delegate,distConfig,generation,pid,proto,purpose,token;'
    'hopeless:etaMs,id,waitedMs;'
    'jobDone:id,seq;'
    'jobEnded:etaMs,id,limitMs,reason,waitedMs,why;'
    'lease:bookMb,bookMeasured,capMb,cwd,id,kind,label,light,runKey,via,'
    'waitMaxMs,worktreeExclusive,worktreeRoot;'
    'localDone:exitCode,id,infra,peakMb,ranMs,task;'
    'more:avoid,id,seq,units;'
    'note:id,text;'
    'placeable:capMb,flutterVersion,id,kind,nodes,works;'
    'placeableReply:id,nodes;'
    'queued:ahead,etaMs,id,why;'
    'refuse:delegate,generation,proto,why;'
    'release:exitCode,id,peakMb,ranMs;'
    'remoteDone:exitCode,id,node,ranMs,task;'
    'remoteLine:id,line,task;'
    'remoteLost:id,node,task,why;'
    'remoteStarted:id,node,slot,task,units;'
    'retire:generation;'
    'retiring:pid;'
    'runLocal:env,hold,id,slot,task,units;'
    'status:id;'
    'statusReply:id,lines;'
    'submit:cwd,flutterVersion,id,kind,label,light,localAllowed,'
    'localBookMb,localBookMeasured,localCapMb,maxRunMs,nodes,prepareKey,'
    'priority,runKey,snapshot,'
    'units,waitMaxMs,work,worktreeExclusive,worktreeRoot;'
    'superseded:id;'
    'unplaceable:id,noNode,stalled,units,why;'
    'welcome:delegate,generation,hash,pid,proto,session';

/// The delegate wire of every kSchedDelegateProtocol ever released: the
/// delegate messages' fields, the delegate hello's, and the shapes of what
/// they carry ([_delegateSurface]). A client of any generation hands the
/// shared daemon its jobs over this, so a change of it -- a field, a
/// nested key -- must come with a new kSchedDelegateProtocol and a new
/// entry here; editing an existing entry is the mistake this catches.
const Map<int, String> _releasedDelegate = <int, String>{
  1:
      'cancel:id;'
      'cancelLocal:id,task;'
      'failed:id,retiring,why;'
      'jobDone:id,seq;'
      'jobEnded:etaMs,id,limitMs,reason,waitedMs,why;'
      'localDone:exitCode,id,infra,peakMb,ranMs,task;'
      'more:avoid,id,seq,units;'
      'note:id,text;'
      'placeable:capMb,flutterVersion,id,kind,nodes,works;'
      'placeableReply:id,nodes;'
      'queued:ahead,etaMs,id,why;'
      'remoteDone:exitCode,id,node,ranMs,task;'
      'remoteLine:id,line,task;'
      'remoteLost:id,node,task,why;'
      'remoteStarted:id,node,slot,task,units;'
      'retiring:pid;'
      'runLocal:env,hold,id,slot,task,units;'
      'status:id;'
      'statusReply:id,lines;'
      'submit:cwd,flutterVersion,id,kind,label,light,localAllowed,'
      'localBookMb,localBookMeasured,localCapMb,maxRunMs,nodes,prepareKey,'
      'runKey,snapshot,'
      'units,waitMaxMs,work,worktreeExclusive,worktreeRoot;'
      'unplaceable:id,noNode,stalled,units,why;'
      '~hello:delegate,distConfig,generation,pid,proto,purpose,token;'
      '~refuse:delegate,generation,proto,why;'
      '~welcome:delegate,generation,hash,pid,proto,session;'
      '~snapshot:base,commit,repoRoot,tree;'
      '~unit:capabilities,id,path,platforms,weightMs;'
      '~work.analyze:dir,options,paths,tool,type;'
      '~work.build:args,tool,toolchain,type;'
      '~work.test:concurrency,coverage,flutterArgs,itest,memScope,package,'
      'type',
  2:
      'cancel:id;'
      'cancelLocal:id,task;'
      'failed:id,retiring,why;'
      'jobDone:id,seq;'
      'jobEnded:etaMs,id,limitMs,reason,waitedMs,why;'
      'localDone:exitCode,id,infra,peakMb,ranMs,task;'
      'more:avoid,id,seq,units;'
      'note:id,text;'
      'placeable:capMb,flutterVersion,id,kind,nodes,works;'
      'placeableReply:id,nodes;'
      'queued:ahead,etaMs,id,why;'
      'remoteDone:exitCode,id,node,ranMs,task;'
      'remoteLine:id,line,task;'
      'remoteLost:id,node,task,why;'
      'remoteStarted:id,node,slot,task,units;'
      'retiring:pid;'
      'runLocal:env,hold,id,slot,task,units;'
      'status:id;'
      'statusReply:id,lines;'
      'submit:cwd,flutterVersion,id,kind,label,light,localAllowed,'
      'localBookMb,localBookMeasured,localCapMb,maxRunMs,nodes,prepareKey,'
      'priority,runKey,snapshot,'
      'units,waitMaxMs,work,worktreeExclusive,worktreeRoot;'
      'unplaceable:id,noNode,stalled,units,why;'
      '~hello:delegate,distConfig,generation,pid,proto,purpose,token;'
      '~refuse:delegate,generation,proto,why;'
      '~welcome:delegate,generation,hash,pid,proto,session;'
      '~snapshot:base,commit,repoRoot,tree;'
      '~unit:capabilities,id,path,platforms,weightMs;'
      '~work.analyze:dir,options,paths,tool,type;'
      '~work.build:args,tool,toolchain,type;'
      '~work.test:concurrency,coverage,flutterArgs,itest,memScope,package,'
      'type',
};

/// The delegate wire as it is now: [kSchedDelegateMessages] with their
/// fields, the hello / refuse / welcome that open a delegate session, and
/// the keys of everything a job carries (each optional key present).
String _delegateSurface() {
  String keys(Map<String, Object?> j) => (j.keys.toList()..sort()).join(',');
  final String r = Directory.systemTemp.absolute.path;
  return <String>[
    _canonical(<String, List<String>>{
      for (final String t in kSchedDelegateMessages)
        t: <String>[
          for (final String f in kSchedMessageFields[t]!)
            if (!(kSchedDelegateOptional[t]?.contains(f) ?? false)) f,
        ],
    }),
    for (final String t in <String>['hello', 'refuse', 'welcome'])
      '~$t:${(List<String>.of(kSchedMessageFields[t]!)..sort()).join(',')}',
    '~snapshot:${keys(SchedSnapshot(repoRoot: r, commit: 'c', base: 'b', tree: 't').toJson())}',
    '~unit:${keys(schedUnitToJson(const SchedUnit(id: 1, path: 'a', weightMs: 1, platforms: <DistPlatform>{DistPlatform.linux}, capabilities: <String>{'golden'})))}',
    '~work.analyze:${keys(const SchedAnalyzeWork(options: <String>[], paths: <String>['lib']).toJson())}',
    '~work.build:${keys(const SchedBuildWork(tool: 'flutter', args: <String>[], toolchain: DistToolchain.android).toJson())}',
    '~work.test:${keys(const SchedTestWork(package: 'fushi', memScope: 'm').toJson())}',
  ].join(';');
}

/// Types sorted, each with its fields sorted: `type:f1,f2;type2:...`.
String _canonical(Map<String, List<String>> table) {
  final List<String> types = table.keys.toList()..sort();
  return <String>[
    for (final String t in types)
      '$t:${(List<String>.of(table[t]!)..sort()).join(',')}',
  ].join(';');
}

void main() {
  test('a behaviour change comes with a new generation', () {
    final Map<String, Object?> recorded =
        jsonDecode(File('tool/$kSchedGenerationFile').readAsStringSync())
            as Map<String, Object?>;
    final String now = schedBehaviourHash('tool');
    expect(
      (recorded['generation'], recorded['behaviourHash']),
      (kSchedGeneration, now),
      reason:
          'the code of the scheduler daemon changed (sched_launch.dart '
          'schedSourceFiles: tool/sched.dart, tool/sched/ and what they '
          'import). Which daemon serves is decided by kSchedGeneration '
          'alone, so: behaviour changed -> bump kSchedGeneration '
          '(sched_protocol.dart) and write {"generation": <new>, '
          '"behaviourHash": "$now"} to tool/$kSchedGenerationFile; a pure '
          'refactor -> write only the new behaviourHash there '
          '(docs/agent/heavy-lease.md 代数与退休)',
    );
  });

  test('message fields change only with a new generation', () {
    const String key = '$kSchedProtocol/$kSchedGeneration';
    final String? pinned = _released[key];
    final String now = _canonical(kSchedMessageFields);
    expect(
      pinned,
      isNotNull,
      reason:
          'protocol/generation $key has no recorded message table: add\n'
          "  '$key': '$now',\nto _released",
    );
    expect(
      now,
      pinned,
      reason:
          'the message fields changed but kSchedProtocol / kSchedGeneration '
          'did not: bump kSchedGeneration (and kSchedProtocol if an older '
          'peer could no longer parse it) and record the new table',
    );
  });

  test('the delegate wire changes only with a new delegate protocol', () {
    final String? pinned = _releasedDelegate[kSchedDelegateProtocol];
    final String now = _delegateSurface();
    expect(
      pinned,
      isNotNull,
      reason:
          'delegate protocol $kSchedDelegateProtocol has no recorded '
          'surface: add\n  $kSchedDelegateProtocol: \'$now\',\nto '
          '_releasedDelegate',
    );
    expect(
      now,
      pinned,
      reason:
          'what a delegating client sends or receives changed but '
          'kSchedDelegateProtocol did not: a shared daemon of another '
          'generation would misread it. Bump kSchedDelegateProtocol '
          '(sched_protocol.dart) and record the new surface',
    );
    for (final String t in kSchedDelegateMessages) {
      expect(kSchedMessageFields, contains(t));
    }
    // What a daemon of the same number may not know. Each is one more thing
    // that has to be right when it is dropped (the test below).
    expect(kSchedDelegateOptional, <String, Set<String>>{
      'submit': <String>{'urgent', 'sinceMs'},
      'cancel': <String>{'begun'},
      'remoteDone': <String>{'infra'},
    });
    expect(
      kSchedDelegateMessages.intersection(<String>{'lease', 'release'}),
      isEmpty,
      reason: 'leases stay with the checkout\'s own daemon',
    );
  });

  test('schedMessage refuses fields and types outside the table', () {
    expect(
      () => schedMessage('lease', <String, Object?>{'bogus': 1}),
      throwsArgumentError,
    );
    expect(
      () => schedMessage('nope', <String, Object?>{}),
      throwsArgumentError,
    );
    expect(
      schedMessage('cancel', <String, Object?>{'id': 'j1'}),
      <String, Object?>{'t': 'cancel', 'id': 'j1'},
    );
  });

  test('a submit round-trips every field', () {
    // Paths the daemon takes are absolute (schedWirePath).
    final String r = Directory.systemTemp.absolute.path;
    final SchedSubmitWire w = SchedSubmitWire(
      id: 'j7',
      kind: SchedJobKind.test,
      label: 'flutter test a_test.dart',
      cwd: '$r/fushi',
      worktreeRoot: r,
      units: <SchedUnit>[
        SchedUnit(
          id: 3,
          path: 'test/a_test.dart',
          weightMs: 1200,
          platforms: <DistPlatform>{DistPlatform.macos},
          capabilities: <String>{'golden'},
        ),
      ],
      work: SchedTestWork(
        package: 'fushi',
        flutterArgs: <String>['--name', 'x'],
        concurrency: 2,
        coverage: true,
      ),
      localBookMb: 4096,
      localCapMb: 12288,
      localAllowed: false,
      snapshot: SchedSnapshot(
        repoRoot: r,
        commit: 'c1',
        base: 'b1',
        tree: 't1',
      ),
      flutterVersion: '3.50.0',
      prepareKey: 'pk',
      nodes: <String>{'self-mac', 'local'},
      light: true,
      worktreeExclusive: true,
      runKey: 'rk',
      waitMax: Duration(minutes: 10),
      maxRun: Duration(minutes: 30),
      priority: SchedPriority.gate,
      urgent: 'why',
      since: DateTime.fromMillisecondsSinceEpoch(1798720000000),
    );
    final Map<String, Object?> j = w.toJson();
    expect(
      j.keys.where((String k) => k != 't').toSet(),
      kSchedMessageFields['submit']!.toSet(),
    );
    final SchedSubmitWire back = SchedSubmitWire.fromJson(j);
    expect(back.toJson(), j);
    expect(back.units.single.platforms, <DistPlatform>{DistPlatform.macos});
    expect(back.units.single.capabilities, <String>{'golden'});
    expect((back.work as SchedTestWork).coverage, isTrue);
    expect(back.snapshot!.tree, 't1');
    expect(back.maxRun, const Duration(minutes: 30));
  });

  test('a guessed weight says so on the wire, a measured one says nothing', () {
    SchedUnit back(bool guessed) => schedUnitFromJson(
      schedUnitToJson(
        SchedUnit(id: 1, path: 'a', weightMs: 1, guessed: guessed),
      ),
    );
    expect(back(true).guessed, isTrue);
    expect(back(false).guessed, isFalse);
    expect(
      schedUnitToJson(const SchedUnit(id: 1, path: 'a', weightMs: 1)).keys,
      <String>['id', 'path', 'weightMs'],
    );
    expect(
      schedUnitsKnownTo(<SchedUnit>[
        const SchedUnit(
          id: 1,
          path: 'a',
          weightMs: 1,
          capabilities: <String>{'dir-links'},
          guessed: true,
        ),
      ], 0).single.guessed,
      isTrue,
    );
  });

  test('a unit that starts processes says so, and only then', () {
    const SchedUnit u = SchedUnit(id: 1, path: 'a', weightMs: 1, spawns: true);
    expect(schedUnitFromJson(schedUnitToJson(u)).spawns, isTrue);
    expect(
      schedUnitsKnownTo(<SchedUnit>[
        const SchedUnit(
          id: 1,
          path: 'a',
          weightMs: 1,
          capabilities: <String>{'dir-links'},
          spawns: true,
        ),
      ], 0).single.spawns,
      isTrue,
    );
  });

  test('a submit without priority (an older client) is normal, and so is one '
      'whose class has no name here; a reason for being urgent is a field an '
      'older daemon drops', () {
    final String r = Directory.systemTemp.absolute.path.replaceAll(r'\', '/');
    final Map<String, Object?> j = SchedSubmitWire(
      id: 'j1',
      kind: SchedJobKind.test,
      label: 'job',
      cwd: r,
      worktreeRoot: r,
      units: const <SchedUnit>[
        SchedUnit(id: 0, path: 'test/a_test.dart', weightMs: 1),
      ],
      work: const SchedTestWork(package: 'fushi'),
      localBookMb: 1,
      localCapMb: 1,
      localAllowed: true,
      snapshot: null,
      flutterVersion: null,
      prepareKey: null,
      nodes: null,
      light: false,
      worktreeExclusive: false,
      runKey: null,
      waitMax: null,
      maxRun: null,
    ).toJson();
    expect(j.containsKey('priority'), isFalse, reason: 'normal is unsaid');
    expect(SchedSubmitWire.fromJson(j).priority, SchedPriority.normal);
    expect(
      SchedSubmitWire.fromJson(<String, Object?>{
        ...j,
        'priority': 'gate',
      }).priority,
      SchedPriority.gate,
    );
    for (final String name in <String>['urgent', 'of a newer client']) {
      expect(
        SchedSubmitWire.fromJson(<String, Object?>{
          ...j,
          'priority': name,
        }).priority,
        SchedPriority.normal,
        reason: name,
      );
    }
    expect(
      () => SchedSubmitWire.fromJson(<String, Object?>{...j, 'priority': 1}),
      throwsFormatException,
    );
    // An older daemon fails a request whose `priority` it does not know:
    // being urgent is never said there, and without its field the request is
    // an ordinary one.
    final Map<String, Object?> urgent = <String, Object?>{
      ...j,
      'urgent': 'every run hangs',
    };
    final SchedSubmitWire back = SchedSubmitWire.fromJson(urgent);
    expect(back.urgent, 'every run hangs');
    expect(back.toJson(), urgent);
    expect(back.toJson().containsKey('priority'), isFalse);
    expect(SchedSubmitWire.fromJson(j).urgent, isNull);
    expect(
      SchedSubmitWire.fromJson(<String, Object?>{...j, 'urgent': ' '}).urgent,
      isNull,
    );
    expect(
      <SchedPriority>[
        for (final SchedPriority asked in SchedPriority.named)
          SchedPriority.of(asked, 'why'),
      ],
      <SchedPriority>[SchedPriority.urgent, SchedPriority.gate],
    );
  });

  test('a lease says why it is urgent, or nothing', () {
    final String r = Directory.systemTemp.absolute.path.replaceAll(r'\', '/');
    Map<String, Object?> lease(String? urgent) => schedLeaseMessage(
      id: 'l1',
      kind: HeavyKind.other,
      label: 'x',
      cwd: r,
      worktreeRoot: null,
      bookMb: 1,
      bookMeasured: false,
      capMb: 1,
      light: false,
      worktreeExclusive: false,
      runKey: null,
      waitMax: null,
      via: null,
      urgent: urgent,
    );
    expect(lease(null).containsKey('urgent'), isFalse);
    expect(SchedLeaseWire.fromJson(lease(null)).urgent, isNull);
    expect(SchedLeaseWire.fromJson(lease('why')).urgent, 'why');
  });

  test('a lease and a job of one checkout, spelled differently, are one '
      'worktree to the daemon; SchedWorktree is made nowhere else', () {
    final String r = Directory.systemTemp.absolute.path;
    final String back = r.replaceAll('/', Platform.pathSeparator);
    final String slash = '${r.replaceAll(r'\', '/')}/';
    final SchedLeaseWire lease = SchedLeaseWire.fromJson(<String, Object?>{
      'id': 'l1',
      'kind': 'test',
      'label': 'flutter test',
      'cwd': back,
      'worktreeRoot': back,
      'bookMb': 1,
      'capMb': 1,
      'worktreeExclusive': true,
    });
    final SchedSubmitWire job = SchedSubmitWire.fromJson(
      SchedSubmitWire(
        id: 'j1',
        kind: SchedJobKind.test,
        label: 'job',
        cwd: slash,
        worktreeRoot: slash,
        units: const <SchedUnit>[
          SchedUnit(id: 0, path: 'test/a_test.dart', weightMs: 1),
        ],
        work: const SchedTestWork(package: 'fushi'),
        localBookMb: 1,
        localCapMb: 1,
        localAllowed: true,
        snapshot: null,
        flutterVersion: null,
        prepareKey: null,
        nodes: null,
        light: false,
        worktreeExclusive: true,
        runKey: null,
        waitMax: null,
        maxRun: null,
      ).toJson(),
    );
    expect(lease.worktree, isNotNull);
    expect(lease.worktree, job.worktree);
    // The daemon compares checkouts only as SchedWorktree, and only the
    // wire decoder (and the history replay) makes one from a path.
    final List<String> makers = <String>[
      for (final File f
          in Directory('tool')
              .listSync(recursive: true)
              .whereType<File>()
              .where((File f) => f.path.endsWith('.dart')))
        if (f.readAsStringSync().contains('SchedWorktree.of('))
          f.path.replaceAll(r'\', '/'),
    ]..sort();
    expect(makers, <String>[
      'tool/sched/sched_model.dart',
      'tool/sched/sched_protocol.dart',
      'tool/test_flow/heavy_replay.dart',
    ]);
  });

  test(
    'a failed write ends the connection instead of being an uncaught '
    'error (macOS errno 54: the peer reset while a reply was in flight)',
    () async {
      final List<Object> uncaught = <Object>[];
      late SchedWire wire;
      // Socket and wire in one error zone, as in the daemon (an error does
      // not cross error zones: it would be "uncaught" for that alone).
      await runZonedGuarded(() async {
        final _BrokenSocket socket = _BrokenSocket();
        wire = SchedWire(socket);
        wire.send(
          schedMessage('note', <String, Object?>{'id': 'x', 'text': 't'}),
        );
        socket.failWrites(
          const SocketException(
            'Connection reset by peer',
            osError: OSError('reset', 54),
          ),
        );
        await wire.closed;
      }, (Object e, StackTrace _) => uncaught.add(e));
      expect(uncaught, isEmpty);
      expect(wire.isClosed, isTrue);
      expect(await wire.closed, isA<SocketException>());
    },
  );
}

/// A socket whose sink fails the way a reset connection's does: [done]
/// completes with the error; reads never come.
class _BrokenSocket extends Stream<Uint8List> implements Socket {
  final StreamController<Uint8List> _in = StreamController<Uint8List>();
  final Completer<void> _done = Completer<void>();

  void failWrites(Object error) => _done.completeError(error);

  @override
  StreamSubscription<Uint8List> listen(
    void Function(Uint8List event)? onData, {
    Function? onError,
    void Function()? onDone,
    bool? cancelOnError,
  }) => _in.stream.listen(
    onData,
    onError: onError,
    onDone: onDone,
    cancelOnError: cancelOnError,
  );

  @override
  Future<void> get done => _done.future;

  @override
  bool setOption(SocketOption option, bool enabled) => true;

  @override
  void write(Object? object) {}

  @override
  void destroy() {
    unawaited(_in.close());
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
