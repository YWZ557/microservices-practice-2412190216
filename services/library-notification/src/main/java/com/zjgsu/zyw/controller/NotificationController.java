package com.zjgsu.zyw.controller;

import com.zjgsu.zyw.context.BaseContext;
import com.zjgsu.zyw.result.Result;
import com.zjgsu.zyw.service.NotificationService;
import lombok.RequiredArgsConstructor;
import lombok.extern.slf4j.Slf4j;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RequestMapping;
import org.springframework.web.bind.annotation.RestController;

@Slf4j
@RestController
@RequestMapping("/notification/reader")
@RequiredArgsConstructor
public class NotificationController {

    private final NotificationService notificationService;

    /** 查询当前读者的站内通知，网关通过 user-info 头传入读者 ID */
    @GetMapping
    public Result list() {
        Integer readerId = BaseContext.getCurrentId();
        log.info("查询读者 {} 的通知", readerId);
        return Result.success(notificationService.listByReader(readerId));
    }
}
