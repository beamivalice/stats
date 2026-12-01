//
//  RAM.swift
//  Tests
//
//  Created by Serhiy Mytrovtsiy on 16/04/2022.
//  Using Swift 5.0.
//  Running on macOS 10.15.
//
//  Copyright © 2022 Serhiy Mytrovtsiy. All rights reserved.
//

import XCTest
import Kit

// Rows of `top -l 0 -stats pid,cpu,mem,command`, which ProcessSampler reads for processes libproc cannot see.
// Memory is reported in real bytes (top's K/M/G are binary units), matching Activity Monitor.
class RAM: XCTestCase {
    private func row(_ raw: String) throws -> ProcessSampler.Sample {
        try XCTUnwrap(ProcessSampler.parseTopRow(Substring(raw)))
    }
    
    func testTopRows() throws {
        var sample = try self.row("3127  0.0  611M   lldb-rpc-server")
        XCTAssertEqual(sample.pid, 3127)
        XCTAssertEqual(sample.command, "lldb-rpc-server")
        XCTAssertEqual(sample.cpu, 0)
        XCTAssertEqual(sample.memory, 611 * 1024 * 1024)
        
        sample = try self.row("174    12.3 1442M+ WindowServer")
        XCTAssertEqual(sample.pid, 174)
        XCTAssertEqual(sample.command, "WindowServer")
        XCTAssertEqual(sample.cpu, 12.3)
        XCTAssertEqual(sample.memory, 1442 * 1024 * 1024)
        
        sample = try self.row("623    0.1  1608K- SafariCloudHisto")
        XCTAssertEqual(sample.pid, 623)
        XCTAssertEqual(sample.memory, 1608 * 1024)
        
        sample = try self.row("7163*  101.5 11G   AutoCAD LT 2023")
        XCTAssertEqual(sample.pid, 7163)
        XCTAssertEqual(sample.command, "AutoCAD LT 2023")
        XCTAssertEqual(sample.cpu, 101.5)
        XCTAssertEqual(sample.memory, 11 * 1024 * 1024 * 1024)
    }
    
    func testKernelTask() throws {
        let sample = try self.row("0      5.0  270M   kernel_task")
        XCTAssertEqual(sample.pid, 0)
        XCTAssertEqual(sample.command, "kernel_task")
        XCTAssertEqual(sample.memory, 270 * 1024 * 1024)
    }
    
    func testSizes() throws {
        XCTAssertEqual(ProcessSampler.bytes("8463M"), 8463 * 1024 * 1024)
        XCTAssertEqual(ProcessSampler.bytes("1.5G+"), Int64(1.5 * 1024 * 1024 * 1024))
        XCTAssertEqual(ProcessSampler.bytes("512B"), 512)
        XCTAssertNil(ProcessSampler.bytes("n/a"))
    }
    
    func testHeaderAndMalformedRowsAreSkipped() {
        XCTAssertNil(ProcessSampler.parseTopRow("PID    %CPU MEM    COMMAND"))
        XCTAssertNil(ProcessSampler.parseTopRow(""))
        XCTAssertNil(ProcessSampler.parseTopRow("174 12.3 1442M"))
    }
}
